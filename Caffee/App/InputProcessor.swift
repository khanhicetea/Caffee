//
//  InputProcessor.swift
//  Caffee
//
//  Created by KhanhIceTea on 24/02/2024.
//

import AppKit
import CoreGraphics
import Foundation
import os

// MARK: - WordBuffer

/// WordBuffer manages the Vietnamese word state during typing.
/// It tracks the current word being typed, handles push/pop operations,
/// and manages recovery mode with a snapshot stack for multi-step rollback.
struct WordBuffer: Sendable {

  enum KeyRole: Sendable {
    case base(index: Int)
    case tone
    case mu
    case gachD
  }

  struct KeyEntry: Sendable {
    let char: Character
    let role: KeyRole
  }

  struct Snapshot: Sendable {
    let wordState: TiengVietState
    let keys: [Character]
    let keyEntries: [KeyEntry]
    let keyTimestamps: [TimeInterval]
    let transformed: String
    let stopProcessing: Bool
    let wasToggleCancelled: Bool
    let rawOverflow: Bool
  }

  struct CommittedWord: Sendable {
    var snapshot: Snapshot
    var trailingSeparators: Int
  }

  static let maxPreviousWords = 8
  static let maxTrailingSeparators = 16
  /// Maximum number of characters retained while typing in raw/recovery mode (URLs, hashes, etc.).
  static let maxRawBufferLength = 64

  var keys: [Character] = []
  private var keyEntries: [KeyEntry] = []
  private var keyTimestamps: [TimeInterval] = []
  var stopProcessing = false
  var wasToggleCancelled = false
  var rawOverflow = false
  var lastTransformed = ""
  var transformed = ""

  private(set) var previousWords: [CommittedWord] = []
  var wordState = TiengVietState.empty

  /// Most recently committed word (compatibility accessor over `previousWords`).
  var previousWord: Snapshot? {
    get { previousWords.last?.snapshot }
    set {
      if let snapshot = newValue {
        if previousWords.isEmpty {
          previousWords.append(CommittedWord(snapshot: snapshot, trailingSeparators: 1))
        } else {
          previousWords[previousWords.count - 1].snapshot = snapshot
          previousWords[previousWords.count - 1].trailingSeparators = 1
        }
      } else if !previousWords.isEmpty {
        previousWords.removeLast()
      }
    }
  }

  /// True when the next `pop` on an empty buffer will immediately restore a previous word
  /// (i.e. only one separator remains between the caret and the top committed word).
  var willRestorePreviousWordOnPop: Bool {
    guard wordState.isBlank, transformed.isEmpty, let top = previousWords.last else { return false }
    return top.trailingSeparators <= 1
  }

  /// Engine options applied to every word started from this buffer.
  var config = EngineConfig() {
    didSet { wordState = .empty(config: config) }
  }

  /// Last valid snapshot for single-step rollback out of recovery mode.
  var lastValidSnapshot: Snapshot?

  /// Populated during `push` when a double-tap or invalid-combo cancels marks back to raw.
  var lastToggleToRaw: (beforeRaw: String, beforeOutput: String, afterOutput: String)?

  /// Inter-key intervals (ms) matching `keys`, computed strictly in RAM for rollover detection.
  var interKeyDeltasMs: [UInt16] {
    guard keyTimestamps.count == keys.count, !keyTimestamps.isEmpty else { return [] }
    var deltas: [UInt16] = [0]
    deltas.reserveCapacity(keyTimestamps.count)
    for i in 1..<keyTimestamps.count {
      let dt = max(0, (keyTimestamps[i] - keyTimestamps[i - 1]) * 1000.0)
      deltas.append(UInt16(min(dt, Double(UInt16.max))))
    }
    return deltas
  }

  func makeSnapshot() -> Snapshot {
    Snapshot(
      wordState: wordState,
      keys: keys,
      keyEntries: keyEntries,
      keyTimestamps: keyTimestamps,
      transformed: transformed,
      stopProcessing: stopProcessing,
      wasToggleCancelled: wasToggleCancelled,
      rawOverflow: rawOverflow
    )
  }

  // MARK: - Word Lifecycle

  mutating func newWord(storePrevious: Bool = false) {
    if !storePrevious {
      previousWords.removeAll()
    } else if !transformed.isEmpty || !keys.isEmpty {
      pushCommittedWord(makeSnapshot())
    } else if !previousWords.isEmpty {
      let lastIndex = previousWords.count - 1
      if previousWords[lastIndex].trailingSeparators < Self.maxTrailingSeparators {
        previousWords[lastIndex].trailingSeparators += 1
      } else {
        previousWords.removeAll()
      }
    }
    resetCurrentWord()
  }

  /// Commits a word that was auto-restored to its raw typed keys at a word boundary.
  mutating func commitRestoredRawWord(_ rawText: String) {
    let rawChars = Array(rawText)
    let rawState = TiengVietState.raw(rawChars, config: config)
    let rawEntries = rawChars.enumerated().map { KeyEntry(char: $1, role: .base(index: $0)) }
    let rawSnapshot = Snapshot(
      wordState: rawState,
      keys: rawChars,
      keyEntries: rawEntries,
      keyTimestamps: [],
      transformed: rawText,
      stopProcessing: true,
      wasToggleCancelled: false,
      rawOverflow: false
    )
    pushCommittedWord(rawSnapshot)
    resetCurrentWord()
  }

  private mutating func pushCommittedWord(_ snapshot: Snapshot) {
    previousWords.append(CommittedWord(snapshot: snapshot, trailingSeparators: 1))
    if previousWords.count > Self.maxPreviousWords {
      previousWords.removeFirst(previousWords.count - Self.maxPreviousWords)
    }
  }

  private mutating func resetCurrentWord() {
    wordState = .empty(config: config)
    keys = []
    keyEntries = []
    keyTimestamps = []
    lastValidSnapshot = nil
    lastToggleToRaw = nil
    stopProcessing = false
    wasToggleCancelled = false
    rawOverflow = false
    lastTransformed = ""
    transformed = ""
  }

  // MARK: - Pop (Backspace)

  mutating func pop(engine: TypingMethod) -> Replacement {
    lastTransformed = transformed

    // Single-step rollback: if we are in recovery and it was caused by the LATEST keystroke
    if stopProcessing, let valid = lastValidSnapshot, keys.count == valid.keys.count + 1 {
      wordState = valid.wordState
      keys = valid.keys
      keyEntries = valid.keyEntries
      keyTimestamps = valid.keyTimestamps
      transformed = valid.transformed
      stopProcessing = valid.stopProcessing
      wasToggleCancelled = valid.wasToggleCancelled
      rawOverflow = valid.rawOverflow
      lastValidSnapshot = nil

      return Self.letSystemDeleteOneCharacter(
        Replacement.diff(from: lastTransformed, to: transformed))
    }

    // Raw mode: the screen is plain text, so remove exactly one character without invoking
    // `engine.pop` on a stale/unparsed `wordState`. Only rebuild if backspacing returns
    // `transformed` to a valid Vietnamese ASCII prefix (and we never overflowed the raw cap).
    if stopProcessing, !transformed.isEmpty {
      _ = keys.popLast()
      _ = keyEntries.popLast()
      _ = keyTimestamps.popLast()
      transformed.removeLast()
      lastValidSnapshot = nil
      if transformed.isEmpty {
        wordState = .empty(config: config)
        keys = []
        keyEntries = []
        keyTimestamps = []
        stopProcessing = false
        wasToggleCancelled = false
        rawOverflow = false
      } else if !wasToggleCancelled, !rawOverflow, transformed.allSatisfy(\.isASCII) {
        let rebuiltChars = Array(transformed)
        let rebuilt = TiengVietState.raw(rebuiltChars, config: config)
        if !rebuilt.needsRecovery && rebuilt.thanhPhanTieng.conLai.isEmpty {
          wordState = rebuilt
          keys = rebuiltChars
          keyEntries = rebuiltChars.enumerated().map { KeyEntry(char: $1, role: .base(index: $0)) }
          keyTimestamps = []
          stopProcessing = false
        }
      }
      return Self.letSystemDeleteOneCharacter(
        Replacement.diff(from: lastTransformed, to: transformed))
    }

    // Normal pop: step across trailing separators and restore previous word on empty buffer
    if wordState.isBlank, !previousWords.isEmpty {
      let lastIndex = previousWords.count - 1
      previousWords[lastIndex].trailingSeparators -= 1
      if previousWords[lastIndex].trailingSeparators <= 0 {
        let prev = previousWords.removeLast().snapshot
        wordState = prev.wordState
        keys = prev.keys
        keyEntries = prev.keyEntries
        keyTimestamps = prev.keyTimestamps
        transformed = prev.transformed
        lastTransformed = transformed
        stopProcessing = prev.stopProcessing
        wasToggleCancelled = prev.wasToggleCancelled
        rawOverflow = prev.rawOverflow
        lastValidSnapshot = nil
      }
      return .none  // Let OS delete the separator that brought us here
    }

    // Normal pop: remove last visible character while preserving mark key history for active marks
    if !wordState.isBlank {
      let poppedIndex = wordState.chuKhongDau.count - 1
      wordState = engine.pop(state: wordState)
      keyEntries.removeAll { entry in
        switch entry.role {
        case .base(let index):
          return index >= poppedIndex
        case .tone:
          return wordState.dauThanh == .bang && !wordState.justRemovedTone
        case .mu:
          return wordState.dauMu == .khongMu && !wordState.circumflexOLocked
        case .gachD:
          return !wordState.gachD
        }
      }
      keys = keyEntries.map(\.char)
      if keyTimestamps.count > keys.count {
        keyTimestamps = Array(keyTimestamps.prefix(keys.count))
      }
    }
    stopProcessing = wordState.needsRecovery

    if stopProcessing {
      transformed = String(keys)
    } else {
      transformed = wordState.transformed
    }

    lastValidSnapshot = nil

    return Self.letSystemDeleteOneCharacter(
      Replacement.diff(from: lastTransformed, to: transformed))
  }

  /// A plain one-character deletion is already what the Backspace key does: let it through.
  private static func letSystemDeleteOneCharacter(_ replacement: Replacement) -> Replacement {
    replacement.deleteCount == 1 && replacement.insert.isEmpty ? .none : replacement
  }

  // MARK: - Push (New Character)

  mutating func push(char: Character, engine: TypingMethod) {
    lastToggleToRaw = nil
    lastTransformed = transformed
    let nowUptime = ProcessInfo.processInfo.systemUptime

    // Raw mode fast path: never re-parse `wordState` on every keystroke ($O(1)$ instead of $O(N^2)$),
    // and bound buffer growth to `maxRawBufferLength` while keeping `Replacement.diff` pass-through.
    if stopProcessing {
      lastValidSnapshot = nil
      if transformed.count >= Self.maxRawBufferLength {
        rawOverflow = true
        transformed.removeFirst()
        if !keys.isEmpty { keys.removeFirst() }
        if !keyEntries.isEmpty { keyEntries.removeFirst() }
        if !keyTimestamps.isEmpty { keyTimestamps.removeFirst() }
        lastTransformed = transformed
      }
      keys.append(char)
      keyEntries.append(KeyEntry(char: char, role: .base(index: keys.count - 1)))
      keyTimestamps.append(nowUptime)
      transformed.append(char)
      return
    }

    // Save current state before mutation
    let snapshot = makeSnapshot()
    keys.append(char)
    keyTimestamps.append(nowUptime)

    let result = engine.push(char: char, state: wordState)

    switch result {
    case .insertRaw(let newState), .applyMark(let newState):
      keyEntries.append(
        KeyEntry(char: char, role: Self.role(from: snapshot.wordState, to: newState)))
      wordState = newState
      stopProcessing = false
      wasToggleCancelled = false
      transformed = wordState.transformed
      // Clear snapshot when we're in valid state; no rollback needed
      lastValidSnapshot = nil

    case .toggleToRaw(let newState):
      keyEntries.append(
        KeyEntry(char: char, role: .base(index: snapshot.wordState.chuKhongDau.count)))
      wordState = newState
      stopProcessing = true
      wasToggleCancelled = true
      // Only the cancelled mark is gone; the other marks stay (tieenss → tiêns).
      transformed = wordState.transformed
      lastValidSnapshot = nil
      lastToggleToRaw = (
        beforeRaw: String(snapshot.keys),
        beforeOutput: snapshot.transformed,
        afterOutput: transformed
      )

    case .recover(let newState):
      keyEntries.append(
        KeyEntry(char: char, role: .base(index: snapshot.wordState.chuKhongDau.count)))
      wordState = newState
      stopProcessing = true
      wasToggleCancelled = false
      // Use keys array which contains ALL typed characters (including tone marks like 's', 'f' etc.)
      transformed = String(keys)

      // If we JUST entered recovery mode, save the snapshot for rollback
      if !snapshot.stopProcessing {
        lastValidSnapshot = snapshot
      }
    }
  }

  private static func role(from oldState: TiengVietState, to newState: TiengVietState) -> KeyRole {
    if newState.chuKhongDau.count > oldState.chuKhongDau.count {
      return .base(index: oldState.chuKhongDau.count)
    }
    if newState.gachD != oldState.gachD {
      return .gachD
    }
    if newState.dauThanh != oldState.dauThanh || newState.justRemovedTone {
      return .tone
    }
    return .mu
  }
}

// MARK: - InputProcessor

/// Thread-safe keyboard event processor synchronized via `OSAllocatedUnfairLock` so `@MainActor`
/// configuration updates (`AppState`) and the dedicated event tap thread (`EventHook`) never race.
final class InputProcessor: @unchecked Sendable {
  struct AutoFixRecord: Sendable {
    let ruleId: UUID?
    let source: SmartAutoFixSource
    let originalWord: String
    let originalSnapshot: WordBuffer.Snapshot
    let replacedWord: String
    let boundaryChar: Character
    let timestamp: Date
  }

  private struct State {
    var engine: TypingMethod
    var typingMethod: TypingMethods
    var keyboardLayout: KeyboardLayout
    var replacementSender: ReplacementSender
    var selectionDetector: SelectionDetector
    var compatibilityPolicy: AppCompatibilityPolicy
    var smartHook: SmartTypingHook?
    var clock: () -> Date = Date.init
    var activeApp = ""
    var wordBuffer = WordBuffer()
    var lastAutoFix: AutoFixRecord?
    var sendingStrategy: SendingStrategy = .batch
    var fixesAutocomplete = false
  }

  private struct PendingDelivery {
    let replacement: Replacement
    let strategy: SendingStrategy
    let checkAutocomplete: Bool
    let sender: ReplacementSender
    let detector: SelectionDetector
  }

  static let newWordKeys: Set<Character> = Set("`!@#$%^&*()-=[]\\;',./~_+{}|:\"<>?")
  static let smartGlidePunctuation: Set<Character> = Set(",.!?;:")
  static let newWordTaskKeys: [TaskKey] = [.enter, .space, .tab]

  private let lock: OSAllocatedUnfairLock<State>

  // MARK: - Thread-Safe Property Accessors

  public var engine: TypingMethod {
    get { lock.withLockUnchecked { $0.engine } }
    set { lock.withLockUnchecked { $0.engine = newValue } }
  }

  public var typingMethod: TypingMethods {
    get { lock.withLockUnchecked { $0.typingMethod } }
    set { lock.withLockUnchecked { $0.typingMethod = newValue } }
  }

  var keyboardLayout: KeyboardLayout {
    get { lock.withLockUnchecked { $0.keyboardLayout } }
    set { lock.withLockUnchecked { $0.keyboardLayout = newValue } }
  }

  var replacementSender: ReplacementSender {
    get { lock.withLockUnchecked { $0.replacementSender } }
    set { lock.withLockUnchecked { $0.replacementSender = newValue } }
  }

  var selectionDetector: SelectionDetector {
    get { lock.withLockUnchecked { $0.selectionDetector } }
    set { lock.withLockUnchecked { $0.selectionDetector = newValue } }
  }

  var compatibilityPolicy: AppCompatibilityPolicy {
    get { lock.withLockUnchecked { $0.compatibilityPolicy } }
    set { lock.withLockUnchecked { $0.compatibilityPolicy = newValue } }
  }

  var smartHook: SmartTypingHook? {
    get { lock.withLockUnchecked { $0.smartHook } }
    set { lock.withLockUnchecked { $0.smartHook = newValue } }
  }

  var clock: () -> Date {
    get { lock.withLockUnchecked { $0.clock } }
    set { lock.withLockUnchecked { $0.clock = newValue } }
  }

  public var activeApp: String {
    get { lock.withLockUnchecked { $0.activeApp } }
    set { lock.withLockUnchecked { $0.activeApp = newValue } }
  }

  /// Word buffer manages the current word state.
  var wordBuffer: WordBuffer {
    get { lock.withLockUnchecked { $0.wordBuffer } }
    set { lock.withLockUnchecked { $0.wordBuffer = newValue } }
  }

  /// Most recent Space/punctuation Smart Glide fix, eligible for 1-Tap Undo on Backspace.
  var lastAutoFix: AutoFixRecord? {
    lock.withLockUnchecked { $0.lastAutoFix }
  }

  /// How replacements are delivered to the active app.
  var sendingStrategy: SendingStrategy {
    lock.withLockUnchecked { $0.sendingStrategy }
  }

  /// Whether the active app may show inline autocomplete (resolved once per app switch).
  var fixesAutocomplete: Bool {
    lock.withLockUnchecked { $0.fixesAutocomplete }
  }

  // MARK: - Init & Configuration

  init(
    method: TypingMethods,
    keyboardLayout: KeyboardLayout = KeyboardUS(),
    replacementSender: ReplacementSender = KeyEventPoster(),
    selectionDetector: SelectionDetector = AccessibilitySelectionDetector(),
    compatibilityPolicy: AppCompatibilityPolicy = DefaultAppCompatibilityPolicy(),
    config: EngineConfig = EngineConfig()
  ) {
    var buffer = WordBuffer()
    buffer.config = config
    let initialState = State(
      engine: method == .telex ? Telex() : VNI(),
      typingMethod: method,
      keyboardLayout: keyboardLayout,
      replacementSender: replacementSender,
      selectionDetector: selectionDetector,
      compatibilityPolicy: compatibilityPolicy,
      wordBuffer: buffer
    )
    self.lock = OSAllocatedUnfairLock(uncheckedState: initialState)
  }

  public func changeTypingMethod(newMethod: TypingMethods) {
    let detector = lock.withLockUnchecked { state -> SelectionDetector in
      state.typingMethod = newMethod
      state.engine = newMethod == .telex ? Telex() : VNI()
      Self.resetWord(in: &state, storePrevious: false)
      return state.selectionDetector
    }
    detector.invalidateCache()
  }

  /// Applies new engine options (foreign consonants, tone placement, spelling check).
  public func changeEngineConfig(_ config: EngineConfig) {
    let detector = lock.withLockUnchecked { state -> SelectionDetector? in
      guard config != state.wordBuffer.config else { return nil }
      state.wordBuffer.config = config
      Self.resetWord(in: &state, storePrevious: false)
      return state.selectionDetector
    }
    detector?.invalidateCache()
  }

  public func changeActiveApp(_ app: String) {
    let detector = lock.withLockUnchecked { state -> SelectionDetector in
      state.activeApp = app
      state.sendingStrategy = state.compatibilityPolicy.replacementStrategy(for: app)
      state.fixesAutocomplete = state.compatibilityPolicy.shouldFixAutocomplete(for: app)
      state.smartHook?.noteAppChanged()
      Self.resetWord(in: &state, storePrevious: false)
      return state.selectionDetector
    }
    detector.invalidateCache()
  }

  // MARK: - Word Operations (delegate to WordBuffer)

  public func newWord(storePrevious: Bool = false) {
    let detector = lock.withLockUnchecked { state -> SelectionDetector in
      Self.resetWord(in: &state, storePrevious: storePrevious)
      return state.selectionDetector
    }
    detector.invalidateCache()
  }

  public func pop() -> Replacement {
    lock.withLockUnchecked { state in
      state.wordBuffer.pop(engine: state.engine)
    }
  }

  public func push(char: Character) {
    lock.withLockUnchecked { state in
      state.wordBuffer.push(char: char, engine: state.engine)
    }
  }

  // MARK: - Main Input Handler

  public func handleEvent(event: CGEvent) -> Unmanaged<CGEvent>? {
    let layout = lock.withLockUnchecked { $0.keyboardLayout }
    let inputEvent = KeyboardInputEvent(event: event, keyboardLayout: layout)
    return handleInputEvent(inputEvent) == .handled ? nil : Unmanaged.passUnretained(event)
  }

  func handleInputEvent(_ event: KeyboardInputEvent) -> InputEventResult {
    let (result, delivery, invalidateDetector) = lock.withLockUnchecked {
      state -> (InputEventResult, PendingDelivery?, SelectionDetector?) in
      Self.processInputEvent(event, state: &state)
    }

    if let delivery {
      Self.executeDelivery(delivery)
    }
    invalidateDetector?.invalidateCache()
    return result
  }

  // MARK: - Private Locked State Machine (never re-acquires `lock`)

  private static func resetWord(in state: inout State, storePrevious: Bool) {
    if !storePrevious {
      state.lastAutoFix = nil
      state.smartHook?.noteHardReset()
    }
    state.wordBuffer.newWord(storePrevious: storePrevious)
  }

  private static func executeDelivery(_ delivery: PendingDelivery) {
    if delivery.checkAutocomplete && delivery.detector.hasHighlightedText() {
      delivery.sender.sendSelectAndReplace(delivery.replacement, strategy: delivery.strategy)
      delivery.detector.invalidateCache()
    } else {
      delivery.sender.sendReplacement(delivery.replacement, strategy: delivery.strategy)
    }
  }

  private static func makeDelivery(
    _ replacement: Replacement,
    state: State,
    checkAutocomplete: Bool
  ) -> PendingDelivery {
    PendingDelivery(
      replacement: replacement,
      strategy: state.sendingStrategy,
      checkAutocomplete: checkAutocomplete && state.fixesAutocomplete,
      sender: state.replacementSender,
      detector: state.selectionDetector
    )
  }

  private static func processInputEvent(
    _ event: KeyboardInputEvent,
    state: inout State
  ) -> (InputEventResult, PendingDelivery?, SelectionDetector?) {
    // Option+Backspace deletes the whole word: capture it before clearing the buffer.
    if event.optionPressed && !event.commandPressed && !event.controlPressed,
      state.keyboardLayout.mapTask(keyCode: event.keyCode) == .delete
    {
      if !state.wordBuffer.transformed.isEmpty {
        state.smartHook?.noteOptionBackspace(
          raw: String(state.wordBuffer.keys),
          output: state.wordBuffer.transformed,
          appBundleId: state.activeApp
        )
      }
      state.lastAutoFix = nil
      state.wordBuffer.newWord(storePrevious: false)
      return (.passThrough, nil, state.selectionDetector)
    }

    // Handle modifier keys (Cmd, Ctrl, Alt) - clear word buffer
    if event.hasBypassModifier {
      resetWord(in: &state, storePrevious: false)
      return (.passThrough, nil, state.selectionDetector)
    }

    // Dispatch based on key type
    if let taskKey = state.keyboardLayout.mapTask(keyCode: event.keyCode) {
      return handleTaskKey(taskKey, state: &state)
    }

    // Prefer what the active layout really types; fall back to the US key map only when the
    // event carries no system information (synthetic input, tests).
    let newChar =
      event.resolvedFromSystem
      ? event.character
      : state.keyboardLayout.mapText(keyCode: event.keyCode, withShift: event.shifted)
    if let newChar {
      return handleTextChar(newChar, state: &state)
    }

    // Anything else (Page Up/Down, Forward Delete, Insert, non-Latin input, ...) may move the
    // caret or change the text, so the current word can no longer be trusted.
    resetWord(in: &state, storePrevious: false)
    return (.passThrough, nil, state.selectionDetector)
  }

  private static func handleTaskKey(
    _ taskKey: TaskKey,
    state: inout State
  ) -> (InputEventResult, PendingDelivery?, SelectionDetector?) {
    if InputProcessor.newWordTaskKeys.contains(taskKey) {
      let boundary: Character =
        switch taskKey {
        case .space: " "
        case .enter: "\n"
        default: "\t"
        }
      if taskKey == .space, let delivery = trySmartGlide(boundaryChar: boundary, state: &state) {
        return (.handled, delivery, state.selectionDetector)
      }
      if taskKey != .space,
        let delivery = tryEnglishTelexAutoFix(
          boundaryChar: boundary,
          appendBoundaryInReplacement: false,
          state: &state
        )
      {
        return (.passThrough, delivery, state.selectionDetector)
      }
      if let delivery = tryRestoreInvalidFinalWord(
        boundaryChar: boundary,
        appendBoundaryInReplacement: taskKey == .space,
        state: &state
      ) {
        return (taskKey == .space ? .handled : .passThrough, delivery, state.selectionDetector)
      }
      state.smartHook?.noteWordCommitted(
        raw: String(state.wordBuffer.keys),
        output: state.wordBuffer.transformed,
        boundary: boundary,
        appBundleId: state.activeApp
      )
      state.lastAutoFix = nil
      resetWord(in: &state, storePrevious: true)
      return (.passThrough, nil, state.selectionDetector)
    } else if taskKey == .delete {
      if let fix = state.lastAutoFix,
        state.wordBuffer.wordState.isBlank,
        state.clock().timeIntervalSince(fix.timestamp) <= 3.0
      {
        let revert = Replacement.diff(
          from: fix.replacedWord + String(fix.boundaryChar),
          to: fix.originalWord + String(fix.boundaryChar)
        )
        let delivery = makeDelivery(revert, state: state, checkAutocomplete: true)
        state.wordBuffer.previousWord = fix.originalSnapshot
        state.lastAutoFix = nil
        state.smartHook?.noteAutoUndone(
          source: fix.source,
          originalWord: fix.originalWord,
          appBundleId: state.activeApp
        )
        return (.handled, delivery, nil)
      }

      state.lastAutoFix = nil
      let isRestoringPreviousWord =
        state.wordBuffer.wordState.isBlank && state.wordBuffer.willRestorePreviousWordOnPop
      state.smartHook?.noteBackspace(
        currentRaw: String(state.wordBuffer.keys),
        currentOutput: state.wordBuffer.transformed,
        isRestoringPreviousWord: isRestoringPreviousWord,
        appBundleId: state.activeApp
      )
      let replacement = state.wordBuffer.pop(engine: state.engine)
      if !isRestoringPreviousWord && state.wordBuffer.wordState.isBlank
        && state.wordBuffer.keys.isEmpty
      {
        state.smartHook?.noteWordDeletedToEmpty(appBundleId: state.activeApp)
      }
      if !replacement.isEmpty {
        let delivery = makeDelivery(replacement, state: state, checkAutocomplete: false)
        return (.handled, delivery, nil)
      }
      return (.passThrough, nil, nil)
    } else {
      // Arrows, Home/End, Escape and F-keys: the caret or focus may have moved.
      resetWord(in: &state, storePrevious: false)
      return (.passThrough, nil, state.selectionDetector)
    }
  }

  private static func handleTextChar(
    _ newChar: Character,
    state: inout State
  ) -> (InputEventResult, PendingDelivery?, SelectionDetector?) {
    // Check if this is a word-ending character (punctuation, etc.) BEFORE processing
    if InputProcessor.newWordKeys.contains(newChar) {
      if InputProcessor.smartGlidePunctuation.contains(newChar),
        let delivery = trySmartGlide(boundaryChar: newChar, state: &state)
      {
        return (.handled, delivery, state.selectionDetector)
      }
      if !InputProcessor.smartGlidePunctuation.contains(newChar),
        let delivery = tryEnglishTelexAutoFix(
          boundaryChar: newChar,
          appendBoundaryInReplacement: true,
          state: &state
        )
      {
        return (.handled, delivery, state.selectionDetector)
      }
      if let delivery = tryRestoreInvalidFinalWord(
        boundaryChar: newChar,
        appendBoundaryInReplacement: true,
        state: &state
      ) {
        return (.handled, delivery, state.selectionDetector)
      }
      state.smartHook?.noteWordCommitted(
        raw: String(state.wordBuffer.keys),
        output: state.wordBuffer.transformed,
        boundary: newChar,
        appBundleId: state.activeApp
      )
      state.lastAutoFix = nil
      resetWord(in: &state, storePrevious: true)
      return (.passThrough, nil, state.selectionDetector)
    }

    state.lastAutoFix = nil
    state.wordBuffer.push(char: newChar, engine: state.engine)
    if let toggle = state.wordBuffer.lastToggleToRaw {
      state.smartHook?.noteToggleToRaw(
        beforeRaw: toggle.beforeRaw,
        beforeOutput: toggle.beforeOutput,
        afterOutput: toggle.afterOutput
      )
    }

    let replacement = Replacement.diff(
      from: state.wordBuffer.lastTransformed, to: state.wordBuffer.transformed)

    // Nothing changed on screen (e.g. redundant horn key in "tuwow"): swallow without AX/poster work.
    if replacement.isEmpty {
      return (.handled, nil, nil)
    }

    // If the only change is the new character itself, let it pass through
    if replacement.deleteCount == 0 && replacement.insert == [newChar] {
      return (.passThrough, nil, nil)
    }

    let delivery = makeDelivery(replacement, state: state, checkAutocomplete: true)
    return (.handled, delivery, nil)
  }

  private static func trySmartGlide(
    boundaryChar: Character,
    state: inout State
  ) -> PendingDelivery? {
    guard let hook = state.smartHook,
      hook.isSmartGlideEnabled || hook.isEnglishTelexAutoFixEnabled,
      !state.wordBuffer.transformed.isEmpty
    else { return nil }

    let prevWord = hook.contextPreviousWord(for: state.activeApp)
    let graphContext = hook.contextForGraph(for: state.activeApp)
    guard
      let match = hook.matchAutoFix(
        wordOutput: state.wordBuffer.transformed,
        rawKeys: String(state.wordBuffer.keys),
        interKeyDeltasMs: state.wordBuffer.interKeyDeltasMs,
        appBundleId: state.activeApp,
        previousWord: prevWord,
        graphContext: graphContext
      )
    else { return nil }

    let originalWord = state.wordBuffer.transformed
    let originalSnapshot = state.wordBuffer.makeSnapshot()
    let replacement = Replacement.diff(
      from: originalWord,
      to: match.replacementText + String(boundaryChar)
    )
    let delivery = makeDelivery(replacement, state: state, checkAutocomplete: true)

    state.lastAutoFix = AutoFixRecord(
      ruleId: match.ruleId,
      source: match.source,
      originalWord: originalWord,
      originalSnapshot: originalSnapshot,
      replacedWord: match.replacementText,
      boundaryChar: boundaryChar,
      timestamp: state.clock()
    )
    let rawKeys = String(state.wordBuffer.keys)
    hook.noteWordCommitted(
      raw: rawKeys,
      output: match.replacementText,
      boundary: boundaryChar,
      appBundleId: state.activeApp
    )
    hook.noteAutoApplied(source: match.source)
    if case .englishTelexDict = match.source {
      state.wordBuffer.commitRestoredRawWord(match.replacementText)
    } else {
      state.wordBuffer.newWord(storePrevious: true)
    }
    return delivery
  }

  /// Restores a common English word mangled by Telex at non-Space word boundaries
  /// (Enter, Tab, parentheses, quotes, slashes, hyphens, etc.).
  private static func tryEnglishTelexAutoFix(
    boundaryChar: Character,
    appendBoundaryInReplacement: Bool,
    state: inout State
  ) -> PendingDelivery? {
    guard let hook = state.smartHook,
      hook.isEnglishTelexAutoFixEnabled,
      !state.wordBuffer.transformed.isEmpty
    else { return nil }

    let originalWord = state.wordBuffer.transformed
    let rawKeys = String(state.wordBuffer.keys)
    guard
      let match = hook.matchEnglishTelexAutoFix(
        wordOutput: originalWord,
        rawKeys: rawKeys,
        appBundleId: state.activeApp
      )
    else { return nil }

    let originalSnapshot = state.wordBuffer.makeSnapshot()
    let target =
      appendBoundaryInReplacement
      ? match.replacementText + String(boundaryChar) : match.replacementText
    let replacement = Replacement.diff(from: originalWord, to: target)
    let delivery = makeDelivery(replacement, state: state, checkAutocomplete: true)

    if appendBoundaryInReplacement {
      state.lastAutoFix = AutoFixRecord(
        ruleId: nil,
        source: match.source,
        originalWord: originalWord,
        originalSnapshot: originalSnapshot,
        replacedWord: match.replacementText,
        boundaryChar: boundaryChar,
        timestamp: state.clock()
      )
    } else {
      state.lastAutoFix = nil
    }

    state.wordBuffer.commitRestoredRawWord(match.replacementText)
    hook.noteWordCommitted(
      raw: rawKeys,
      output: match.replacementText,
      boundary: boundaryChar,
      appBundleId: state.activeApp
    )
    hook.noteAutoApplied(source: match.source)
    return delivery
  }

  /// Auto-restores an unambiguously invalid final syllable back to its raw typed keys at a word
  /// boundary (Space, Enter, Tab, or punctuation).
  private static func tryRestoreInvalidFinalWord(
    boundaryChar: Character,
    appendBoundaryInReplacement: Bool,
    state: inout State
  ) -> PendingDelivery? {
    guard state.wordBuffer.config.spellingCheck,
      state.wordBuffer.config.restoreInvalidWordOnSpace,
      !state.wordBuffer.stopProcessing,
      !state.wordBuffer.wordState.isBlank,
      !(state.wordBuffer.wordState.circumflexOLocked
        && state.wordBuffer.wordState.thanhPhanTieng.coda == .none)
    else { return nil }

    let rawKeys = String(state.wordBuffer.keys)
    let originalWord = state.wordBuffer.transformed
    guard !rawKeys.isEmpty,
      rawKeys != originalWord,
      !TiengVietValidator.isValidFinalSyllable(state.wordBuffer.wordState)
    else { return nil }

    let originalSnapshot = state.wordBuffer.makeSnapshot()
    let target = appendBoundaryInReplacement ? rawKeys + String(boundaryChar) : rawKeys
    let replacement = Replacement.diff(from: originalWord, to: target)
    let delivery = makeDelivery(replacement, state: state, checkAutocomplete: true)

    if appendBoundaryInReplacement {
      state.lastAutoFix = AutoFixRecord(
        ruleId: nil,
        source: .telexHeuristic,
        originalWord: originalWord,
        originalSnapshot: originalSnapshot,
        replacedWord: rawKeys,
        boundaryChar: boundaryChar,
        timestamp: state.clock()
      )
    } else {
      state.lastAutoFix = nil
    }

    state.wordBuffer.commitRestoredRawWord(rawKeys)
    state.smartHook?.noteWordCommitted(
      raw: rawKeys,
      output: rawKeys,
      boundary: boundaryChar,
      appBundleId: state.activeApp
    )
    return delivery
  }
}
