@preconcurrency import ApplicationServices
import Carbon
import Cocoa
import Foundation
import os

enum Log {
  static let tap = Logger(subsystem: "com.khanhicetea.Caffee", category: "tap")
  static let app = Logger(subsystem: "com.khanhicetea.Caffee", category: "app")
  static let automation = Logger(subsystem: "com.khanhicetea.Caffee", category: "automation")
  static let accessibility = Logger(subsystem: "com.khanhicetea.Caffee", category: "accessibility")
  static let smart = Logger(subsystem: "com.khanhicetea.Caffee", category: "smart")

  static let subsystem = "com.khanhicetea.Caffee"
}

/// Health of the global keyboard event tap, surfaced in the menu bar.
enum TapStatus: Equatable, Sendable {
  /// No tap has been requested yet (e.g. waiting for Accessibility permission).
  case inactive
  case active
  /// `CGEvent.tapCreate` failed.
  case failed
  /// A tap exists but Accessibility trust was revoked while running.
  case permissionRevoked

  var isHealthy: Bool { self == .active || self == .inactive }
}

private struct UncheckedSendableBox<Value>: @unchecked Sendable {
  let value: Value
}

/// Owns the global keyboard event tap on a dedicated `.userInteractive` thread so UI work on
/// the main run loop never stalls keystroke processing.
///
/// Mutable state is synchronized with `OSAllocatedUnfairLock`. UI publications to `@MainActor`
/// `AppState` use a monotonic `publishGeneration` so stale async dispatches can never overwrite
/// newer state, and publish synchronously when already on the main thread.
final class EventHook: @unchecked Sendable {

  private struct HookState: @unchecked Sendable {
    var processing = false
    var secureInputActive = false
    var tapStatus: TapStatus = .inactive
    var tapRecoveryCount = 0
    var eventTap: CFMachPort?
    var runLoopSource: CFRunLoopSource?
    var tapRunLoop: CFRunLoop?
    var tapThread: Thread?
    var tapExitedSemaphore: DispatchSemaphore?
    var tapUserInfo: Unmanaged<EventHook>?
    weak var appState: AppState?
    var publishGeneration: UInt64 = 0
    var appliedGeneration: UInt64 = 0
  }

  let inputProcessor: InputProcessor

  private let lock = OSAllocatedUnfairLock(initialState: HookState())
  /// Main-run-loop timer polling Secure Input and Accessibility trust.
  private var secureInputTimer: Timer?
  private let secureInputChecker: () -> Bool
  private let trustChecker: () -> Bool
  /// Whether real key events must queue behind pending synthetic output.
  private let isOutputBusy: () -> Bool
  /// Re-posts a real key event behind pending synthetic output.
  private let repostEvent: (CGEvent) -> Void

  // MARK: - Thread-Safe Property Accessors

  var eventTap: CFMachPort? {
    lock.withLock { $0.eventTap }
  }

  var processing: Bool {
    get { lock.withLock { $0.processing } }
    set { lock.withLock { $0.processing = newValue } }
  }

  var appState: AppState? {
    get { lock.withLock { $0.appState } }
    set { lock.withLock { $0.appState = newValue } }
  }

  var secureInputActive: Bool {
    lock.withLock { $0.secureInputActive }
  }

  var tapStatus: TapStatus {
    lock.withLock { $0.tapStatus }
  }

  /// Tracks how many times the tap has been auto-recovered.
  var tapRecoveryCount: Int {
    lock.withLock { $0.tapRecoveryCount }
  }

  /// Current monotonic publication generation (exposed for tests).
  var currentPublishGeneration: UInt64 {
    lock.withLock { $0.publishGeneration }
  }

  init(
    inputProcessor: InputProcessor,
    poster: KeyEventPoster = KeyEventPoster(),
    secureInputChecker: @escaping () -> Bool = { IsSecureEventInputEnabled() },
    trustChecker: @escaping () -> Bool = { AXIsProcessTrusted() },
    isOutputBusy: (() -> Bool)? = nil,
    repostEvent: ((CGEvent) -> Void)? = nil
  ) {
    self.inputProcessor = inputProcessor
    self.secureInputChecker = secureInputChecker
    self.trustChecker = trustChecker
    self.isOutputBusy = isOutputBusy ?? { poster.isBusy }
    self.repostEvent = repostEvent ?? { poster.repost($0) }
  }

  func setEnabled(_ value: Bool) {
    lock.withLock { $0.processing = value }
    inputProcessor.newWord()
  }

  // Removes the event tap before the application terminates.
  func destroy() {
    if Thread.isMainThread {
      secureInputTimer?.invalidate()
      secureInputTimer = nil
    } else {
      DispatchQueue.main.sync { [self] in
        secureInputTimer?.invalidate()
        secureInputTimer = nil
      }
    }

    let teardown = lock.withLockUnchecked {
      state -> (
        tap: CFMachPort?,
        source: CFRunLoopSource?,
        runLoop: CFRunLoop?,
        thread: Thread?,
        exited: DispatchSemaphore?,
        userInfo: Unmanaged<EventHook>?,
        appState: AppState?,
        generation: UInt64
      ) in
      let captured = (
        state.eventTap,
        state.runLoopSource,
        state.tapRunLoop,
        state.tapThread,
        state.tapExitedSemaphore,
        state.tapUserInfo,
        state.appState,
        state.publishGeneration &+ 1
      )
      state.eventTap = nil
      state.runLoopSource = nil
      state.tapRunLoop = nil
      state.tapThread = nil
      state.tapExitedSemaphore = nil
      state.tapUserInfo = nil
      state.secureInputActive = false
      state.tapStatus = .inactive
      state.publishGeneration = captured.7
      state.appState = nil
      return captured
    }

    // Stop the tap and dedicated run loop OUTSIDE the lock so any in-flight callback can finish.
    if let eventTap = teardown.tap {
      CGEvent.tapEnable(tap: eventTap, enable: false)
    }
    if let runLoop = teardown.runLoop, let source = teardown.source {
      CFRunLoopRemoveSource(runLoop, source, .commonModes)
    }
    if let eventTap = teardown.tap {
      CFMachPortInvalidate(eventTap)
    }
    if let runLoop = teardown.runLoop {
      CFRunLoopStop(runLoop)
    }
    if let exited = teardown.exited, Thread.current != teardown.thread {
      _ = exited.wait(timeout: .now() + 2.0)
    }
    // Safe to release only after the tap thread has exited CFRunLoopRun().
    teardown.userInfo?.release()

    publishToMainActor(
      generation: teardown.generation,
      secureInput: false,
      tapStatus: .inactive,
      appState: teardown.appState
    )
  }

  private func publish(tapStatus status: TapStatus) {
    let update = lock.withLock {
      state -> (changed: Bool, gen: UInt64, secure: Bool, appState: AppState?) in
      let changed = state.tapStatus != status
      state.tapStatus = status
      if changed {
        state.publishGeneration &+= 1
      }
      return (changed, state.publishGeneration, state.secureInputActive, state.appState)
    }
    if update.changed || Thread.isMainThread {
      publishToMainActor(
        generation: update.gen,
        secureInput: update.secure,
        tapStatus: status,
        appState: update.appState
      )
    }
  }

  private func publishToMainActor(
    generation: UInt64,
    secureInput: Bool,
    tapStatus: TapStatus,
    appState: AppState?
  ) {
    guard let appState else { return }

    if Thread.isMainThread {
      MainActor.assumeIsolated {
        let shouldApply = lock.withLock { state -> Bool in
          guard generation >= state.appliedGeneration else { return false }
          state.appliedGeneration = generation
          return true
        }
        guard shouldApply else { return }
        if appState.secureInputActive != secureInput {
          appState.secureInputActive = secureInput
        }
        if appState.tapStatus != tapStatus {
          appState.tapStatus = tapStatus
        }
      }
      return
    }

    let appStateBox = UncheckedSendableBox(value: appState)
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      MainActor.assumeIsolated {
        let snapshot = self.lock.withLock {
          state -> (target: AppState, secure: Bool, status: TapStatus)? in
          guard generation > state.appliedGeneration else { return nil }
          state.appliedGeneration = state.publishGeneration
          let target = state.appState ?? appStateBox.value
          return (target, state.secureInputActive, state.tapStatus)
        }
        guard let snapshot else { return }
        if snapshot.target.secureInputActive != snapshot.secure {
          snapshot.target.secureInputActive = snapshot.secure
        }
        if snapshot.target.tapStatus != snapshot.status {
          snapshot.target.tapStatus = snapshot.status
        }
      }
    }
  }

  // Sets up the event tap on a dedicated `.userInteractive` thread with its own CFRunLoop.
  func setupEventTap(give appState: AppState) {
    precondition(Thread.isMainThread)
    destroy()
    lock.withLock { $0.appState = appState }
    startSecureInputMonitoring()

    // Don't let a hung target app stall Accessibility queries.
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Focused.defaultMessagingTimeout)

    let eventMask =
      (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
      | (1 << CGEventType.flagsChanged.rawValue)
      | (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.rightMouseDown.rawValue)
      | (1 << CGEventType.otherMouseDown.rawValue)

    // The tap callback gets this pointer; retain it until `destroy()` joins the tap thread
    // so a late callback can never see a freed hook.
    let userInfo = Unmanaged.passRetained(self)
    guard
      let eventTap = CGEvent.tapCreate(
        tap: .cgSessionEventTap,
        place: .headInsertEventTap,
        options: .defaultTap,
        eventsOfInterest: CGEventMask(eventMask),
        callback: eventTapCallback,
        userInfo: UnsafeMutableRawPointer(userInfo.toOpaque())
      )
    else {
      userInfo.release()
      Log.tap.error("Failed to create event tap (Accessibility trusted: \(self.trustChecker()))")
      publish(tapStatus: .failed)
      return
    }

    guard let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0) else {
      CFMachPortInvalidate(eventTap)
      userInfo.release()
      Log.tap.error("Failed to create run loop source for event tap")
      publish(tapStatus: .failed)
      return
    }

    let started = DispatchSemaphore(value: 0)
    let exited = DispatchSemaphore(value: 0)
    let sourceBox = UncheckedSendableBox(value: runLoopSource)
    let tapBox = UncheckedSendableBox(value: eventTap)

    let thread = Thread { [weak self] in
      let rl = CFRunLoopGetCurrent()!
      CFRunLoopAddSource(rl, sourceBox.value, .commonModes)
      CGEvent.tapEnable(tap: tapBox.value, enable: true)

      if let self {
        self.lock.withLock { state in
          state.tapRunLoop = rl
        }
      }
      started.signal()

      CFRunLoopRun()

      exited.signal()
    }
    thread.name = "com.khanhicetea.Caffee.eventTap"
    thread.qualityOfService = .userInteractive

    lock.withLockUnchecked { state in
      state.eventTap = eventTap
      state.runLoopSource = runLoopSource
      state.tapThread = thread
      state.tapExitedSemaphore = exited
      state.tapUserInfo = userInfo
    }

    thread.start()
    started.wait()
    publish(tapStatus: .active)
  }

  // Secure Input suppresses keyboard tap callbacks, so do not use them as the only
  // source of state updates. Common modes keep polling while a menu is open.
  func startSecureInputMonitoring() {
    precondition(Thread.isMainThread)
    secureInputTimer?.invalidate()
    refreshSecureInputState()
    let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
      guard let self else {
        timer.invalidate()
        return
      }
      MainActor.assumeIsolated {
        let isSecureInput = self.refreshSecureInputState()
        guard let eventTap = self.eventTap else { return }
        if !self.trustChecker() {
          self.handlePermissionRevoked()
        } else if !isSecureInput && !CGEvent.tapIsEnabled(tap: eventTap) {
          self.recoverEventTap()
        } else if self.tapStatus == .permissionRevoked {
          if let appState = self.appState {
            self.setupEventTap(give: appState)
          }
        }
      }
    }
    timer.tolerance = 0.1
    secureInputTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  /// Samples the current Secure Input state. Safe to call from both the dedicated event tap
  /// thread and `@MainActor`; performs zero main-thread hops on unchanged keystrokes.
  @discardableResult
  func refreshSecureInputState() -> Bool {
    let isSecureInput = secureInputChecker()
    let update = lock.withLock {
      state -> (changed: Bool, gen: UInt64, status: TapStatus, appState: AppState?) in
      let changed = state.secureInputActive != isSecureInput
      if changed {
        state.secureInputActive = isSecureInput
        state.publishGeneration &+= 1
      }
      return (changed, state.publishGeneration, state.tapStatus, state.appState)
    }

    if update.changed {
      // Never reuse a word typed before entering or leaving a protected field.
      inputProcessor.newWord()
    }

    // On the tap thread, only dispatch to MainActor when Secure Input actually changed (0 hops on
    // 99.99% of keystrokes). On the main thread, publish synchronously so UI stays exact.
    if update.changed || Thread.isMainThread {
      publishToMainActor(
        generation: update.gen,
        secureInput: isSecureInput,
        tapStatus: update.status,
        appState: update.appState
      )
    }
    return isSecureInput
  }

  @MainActor
  private func handlePermissionRevoked() {
    let state = appState
    destroy()
    lock.withLock { $0.appState = state }
    publish(tapStatus: .permissionRevoked)
    state?.permission.refresh()
    state?.permission.start()
  }

  private func recoverEventTap() {
    let (tap, count, wasRevoked) = lock.withLock { state -> (CFMachPort?, Int, Bool) in
      guard let tap = state.eventTap else { return (nil, state.tapRecoveryCount, false) }
      state.tapRecoveryCount += 1
      return (tap, state.tapRecoveryCount, state.tapStatus == .permissionRevoked)
    }
    guard let tap else { return }
    CGEvent.tapEnable(tap: tap, enable: true)
    Log.tap.notice("Event tap auto-recovered (count: \(count))")
    if wasRevoked && trustChecker() {
      publish(tapStatus: .active)
    }
  }

  /// Returns `result` unchanged unless earlier synthetic output is still being posted. In that
  /// case a key that would pass straight through is re-posted behind the pending output
  /// (and swallowed here), so replacements and real keys always reach the app in order.
  private func ordered(
    _ result: Unmanaged<CGEvent>?, for event: CGEvent
  ) -> Unmanaged<CGEvent>? {
    guard result != nil, isOutputBusy() else { return result }
    repostEvent(event)
    return nil
  }

  func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
    // The event belongs to the system for the duration of the callback: pass it back
    // unretained, never `passRetained` (that leaks one reference per event).
    let passThrough = Unmanaged.passUnretained(event)

    // A disabled tap may stop sending normal callbacks. The timer also checks it.
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      recoverEventTap()
      return passThrough
    }

    // Never reprocess what Caffee itself posted.
    if KeyEventPoster.isSynthetic(event) {
      return passThrough
    }

    // Always use a fresh system sample, not the last timer/UI value, for safety.
    let isSecureInput = refreshSecureInputState()

    switch type {
    case .keyDown:
      let isEnabled = lock.withLock { $0.processing }
      let result =
        isEnabled && !isSecureInput ? inputProcessor.handleEvent(event: event) : passThrough
      return ordered(result, for: event)
    case .keyUp, .flagsChanged:
      return ordered(passThrough, for: event)
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      inputProcessor.newWord()
      return ordered(passThrough, for: event)
    default:
      return passThrough
    }
  }
}

// Callback function for the event tap (runs directly on the dedicated event tap thread).
func eventTapCallback(
  proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
  guard let refcon else { return Unmanaged.passUnretained(event) }
  let eventHook = Unmanaged<EventHook>.fromOpaque(refcon).takeUnretainedValue()
  return eventHook.handleEvent(type: type, event: event)
}
