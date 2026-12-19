//
//  SelectionDetector.swift
//  Caffee
//

@preconcurrency import ApplicationServices
import Foundation
import os

protocol SelectionDetector {
  func hasHighlightedText() -> Bool
  func invalidateCache()
}

/// Detects highlighted text (such as browser inline autocomplete) with zero per-keystroke IPC
/// when an `AXObserver` is attached to the frontmost application.
///
/// The `AXObserver` runs on the main run loop and pushes focus/selection changes into a
/// lock-protected RAM cache. The event tap thread reads that cache directly in `hasHighlightedText()`
/// without touching IPC. When the observer cannot attach or has not populated yet, it falls back
/// to a short throttled check (reusing the cached focused `AXUIElement` when available).
final class AccessibilitySelectionDetector: SelectionDetector, @unchecked Sendable {

  /// AX roles that are never text-input or inline-autocomplete elements; skip IPC immediately.
  static let nonTextRoles: Set<String> = [
    kAXButtonRole,
    kAXCheckBoxRole,
    kAXMenuItemRole,
    kAXScrollAreaRole,
    kAXGroupRole,
    kAXRadioButtonRole,
    kAXMenuRole,
    kAXMenuBarRole,
    kAXMenuBarItemRole,
    kAXToolbarRole,
    kAXImageRole,
    kAXSliderRole,
    kAXPopUpButtonRole,
    kAXDisclosureTriangleRole,
  ]

  private struct CacheState: @unchecked Sendable {
    var highlightedTextCached = false
    var highlightedTextCheckedAt: Date = .distantPast
    var observerActive = false
    var observerPopulated = false
    var focusedElement: AXUIElement?
    var focusedRole: String?
    var onFocusedElementChanged: (@Sendable () -> Void)?
  }

  private struct ObserverState: @unchecked Sendable {
    var observer: AXObserver?
    var appElement: AXUIElement?
    var pid: pid_t = 0
  }

  private let state: OSAllocatedUnfairLock<CacheState>
  private let observerState = OSAllocatedUnfairLock(initialState: ObserverState())
  private let highlightedTextThrottle: TimeInterval
  private let clock: @Sendable () -> Date
  private let fallbackChecker: @Sendable (AXUIElement?) -> Bool

  /// Optional callback fired whenever the active app moves focus to a different UI element
  /// (used to reset a stale word buffer inside the same app).
  var onFocusedElementChanged: (@Sendable () -> Void)? {
    get { state.withLock { $0.onFocusedElementChanged } }
    set { state.withLock { $0.onFocusedElementChanged = newValue } }
  }

  init(
    highlightedTextThrottle: TimeInterval = 0.05,
    clock: @escaping @Sendable () -> Date = Date.init,
    fallbackChecker: (@Sendable (AXUIElement?) -> Bool)? = nil
  ) {
    self.highlightedTextThrottle = highlightedTextThrottle
    self.clock = clock
    self.fallbackChecker =
      fallbackChecker
      ?? { cachedElement in
        if let cachedElement {
          return Focused.hasHighlightedText(in: cachedElement)
        }
        return Focused.hasHighlightedText()
      }
    self.state = OSAllocatedUnfairLock(initialState: CacheState())
  }

  deinit {
    detachObserver()
  }

  // MARK: - AXObserver Lifecycle (Main Run Loop)

  /// Attaches an `AXObserver` to `pid` on the main run loop so focus and selection updates are
  /// pushed into RAM instead of polled on the typing hot path.
  @MainActor
  func observeApplication(pid: pid_t) {
    let alreadyObserving = observerState.withLock { $0.pid == pid && $0.observer != nil }
    if alreadyObserving { return }

    stopObserving()
    guard pid > 0, AXIsProcessTrusted() else { return }

    var newObserver: AXObserver?
    let createResult = AXObserverCreate(pid, axSelectionObserverCallback, &newObserver)
    guard createResult == .success, let observer = newObserver else {
      Log.accessibility.debug("AXObserverCreate failed for pid=\(pid): \(createResult.rawValue)")
      return
    }

    let appElement = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(appElement, Focused.defaultMessagingTimeout)

    let refcon = Unmanaged.passUnretained(self).toOpaque()
    let focusResult = AXObserverAddNotification(
      observer, appElement, kAXFocusedUIElementChangedNotification as CFString, refcon)
    let selectionResult = AXObserverAddNotification(
      observer, appElement, kAXSelectedTextChangedNotification as CFString, refcon)

    let focusOK = focusResult == .success || focusResult == .notificationAlreadyRegistered
    let selectionOK =
      selectionResult == .success || selectionResult == .notificationAlreadyRegistered

    guard focusOK || selectionOK else {
      Log.accessibility.debug(
        "AXObserverAddNotification failed for pid=\(pid): focus=\(focusResult.rawValue), selection=\(selectionResult.rawValue)"
      )
      return
    }

    CFRunLoopAddSource(
      CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)

    observerState.withLock { s in
      s.observer = observer
      s.appElement = appElement
      s.pid = pid
    }

    // Seed the cache once during app switch (off the typing hot path).
    if let focused = appElement.getAXUIElementAttribute(property: kAXFocusedUIElementAttribute) {
      let role = Focused.role(of: focused)
      let highlighted =
        if let role, Self.nonTextRoles.contains(role) {
          false
        } else {
          Focused.hasHighlightedText(in: focused)
        }
      let now = clock()
      state.withLock { s in
        s.focusedElement = focused
        s.focusedRole = role
        s.highlightedTextCached = highlighted
        s.highlightedTextCheckedAt = now
        s.observerActive = selectionOK
        // Wait for an actual `kAXSelectedTextChangedNotification` before trusting push-only RAM
        // cache: some apps (e.g. Chromium before AX tree activation) register the notification
        // without emitting it, so seeding `observerPopulated = true` here could hide autocomplete.
        s.observerPopulated = false
      }
    } else {
      state.withLock { s in
        s.observerActive = selectionOK
        s.observerPopulated = false
      }
    }
  }

  /// Detaches any active `AXObserver` and clears cached focus/selection state.
  @MainActor
  func stopObserving() {
    detachObserver()
    state.withLock { s in
      s.observerActive = false
      s.observerPopulated = false
      s.focusedElement = nil
      s.focusedRole = nil
      s.highlightedTextCached = false
      s.highlightedTextCheckedAt = .distantPast
    }
  }

  private func detachObserver() {
    let detached = observerState.withLock { s -> (AXObserver?, AXUIElement?) in
      let pair = (s.observer, s.appElement)
      s.observer = nil
      s.appElement = nil
      s.pid = 0
      return pair
    }
    guard let observer = detached.0 else { return }
    if let appElement = detached.1 {
      AXObserverRemoveNotification(
        observer, appElement, kAXFocusedUIElementChangedNotification as CFString)
      AXObserverRemoveNotification(
        observer, appElement, kAXSelectedTextChangedNotification as CFString)
    }
    CFRunLoopRemoveSource(
      CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
  }

  // MARK: - AXObserver Notification Handling (Main Run Loop)

  fileprivate func handleObserverNotification(element: AXUIElement, notification: CFString) {
    let name = notification as String
    if name == kAXFocusedUIElementChangedNotification {
      let role = Focused.role(of: element)
      let highlighted =
        if let role, Self.nonTextRoles.contains(role) {
          false
        } else {
          Focused.hasHighlightedText(in: element)
        }
      let now = clock()
      let callback = state.withLock { s -> (@Sendable () -> Void)? in
        s.focusedElement = element
        s.focusedRole = role
        s.highlightedTextCached = highlighted
        s.highlightedTextCheckedAt = now
        return s.onFocusedElementChanged
      }
      callback?()
    } else if name == kAXSelectedTextChangedNotification {
      let role = Focused.role(of: element)
      let highlighted =
        if let role, Self.nonTextRoles.contains(role) {
          false
        } else {
          Focused.hasHighlightedText(in: element)
        }
      let now = clock()
      state.withLock { s in
        s.focusedElement = element
        if let role {
          s.focusedRole = role
        }
        s.highlightedTextCached = highlighted
        s.highlightedTextCheckedAt = now
        if s.observerActive {
          s.observerPopulated = true
        }
      }
    }
  }

  // MARK: - SelectionDetector Hot Path (Event Tap Thread)

  func hasHighlightedText() -> Bool {
    let decision = state.withLock { s -> (useCached: Bool, value: Bool, element: AXUIElement?) in
      // 1. Non-text element: never has inline text autocomplete; skip IPC.
      if let role = s.focusedRole, Self.nonTextRoles.contains(role) {
        return (true, false, nil)
      }
      // 2. Observer active and populated: return RAM cache with 0 IPC!
      if s.observerActive && s.observerPopulated {
        return (true, s.highlightedTextCached, nil)
      }
      // 3. Fallback throttle window.
      let now = clock()
      if now.timeIntervalSince(s.highlightedTextCheckedAt) < highlightedTextThrottle {
        return (true, s.highlightedTextCached, nil)
      }
      return (false, false, s.focusedElement)
    }

    if decision.useCached {
      return decision.value
    }

    // Perform AX IPC outside the lock so main-thread observer updates never wait on IPC.
    let result = fallbackChecker(decision.element)
    let now = clock()
    state.withLock { s in
      if !(s.observerActive && s.observerPopulated) {
        s.highlightedTextCached = result
        s.highlightedTextCheckedAt = now
      }
    }
    return result
  }

  func invalidateCache() {
    state.withLock { s in
      s.highlightedTextCheckedAt = .distantPast
      // After replacing highlighted autocomplete text or starting a new word, do not let a stale
      // `true` persist while waiting for the next async `kAXSelectedTextChangedNotification`.
      if s.observerPopulated && s.highlightedTextCached {
        s.highlightedTextCached = false
      }
    }
  }

  // MARK: - Test Support

  /// Updates the observer-backed cache directly for deterministic unit tests.
  func updateObservedStateForTesting(
    observerActive: Bool,
    observerPopulated: Bool,
    focusedRole: String?,
    highlighted: Bool
  ) {
    let now = clock()
    state.withLock { s in
      s.observerActive = observerActive
      s.observerPopulated = observerPopulated
      s.focusedRole = focusedRole
      s.highlightedTextCached = highlighted
      s.highlightedTextCheckedAt = now
    }
  }
}

private func axSelectionObserverCallback(
  _ observer: AXObserver,
  _ element: AXUIElement,
  _ notification: CFString,
  _ refcon: UnsafeMutableRawPointer?
) {
  guard let refcon else { return }
  let detector = Unmanaged<AccessibilitySelectionDetector>.fromOpaque(refcon).takeUnretainedValue()
  detector.handleObserverNotification(element: element, notification: notification)
}
