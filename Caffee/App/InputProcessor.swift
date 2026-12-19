//
//  InputProcessor.swift
//  Caffee
//
//  Created by KhanhIceTea on 24/02/2024.
//

import AppKit
import CoreGraphics
import Foundation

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
    let transformed: String
    let stopProcessing: Bool
    let wasToggleCancelled: Bool
  }

  struct CommittedWord: Sendable {
    var snapshot: Snapshot
    var trailingSeparators: Int
  }

  static let maxPreviousWords = 8
  static let maxTrailingSeparators = 16

  var keys: [Character] = []
  private var keyEntries: [KeyEntry] = []
  var stopProcessing = false
  var wasToggleCancelled = false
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
    guard wordState.isBlank, let top = previousWords.last else { return false }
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

  func makeSnapshot() -> Snapshot {
    Snapshot(
      wordState: wordState,
      keys: keys,
      keyEntries: keyEntries,
      transformed: transformed,
      stopProcessing: stopProcessing,
      wasToggleCancelled: wasToggleCancelled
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
    let rawState = rawChars.reduce(TiengVietState.empty(config: config)) { $0.push($1) }
    let rawEntries = rawChars.enumerated().map { KeyEntry(char: $1, role: .base(index: $0)) }
    let rawSnapshot = Snapshot(
      wordState: rawState,
      keys: rawChars,
      keyEntries: rawEntries,
      transformed: rawText,
      stopProcessing: true,
      wasToggleCancelled: false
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
    lastValidSnapshot = nil
    lastToggleToRaw = nil
    stopProcessing = false
    wasToggleCancelled = false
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
      transformed = valid.transformed
      stopProcessing = valid.stopProcessing
      wasToggleCancelled = valid.wasToggleCancelled
      lastValidSnapshot = nil

      return Self.letSystemDeleteOneCharacter(
        Replacement.diff(from: lastTransformed, to: transformed))
    }

    // Raw mode: the screen is plain text, so remove exactly one character. Rebuilding it from the
    // state would lose keys that were used as marks before recovery (texting⌫ → tetin).
    if stopProcessing, !transformed.isEmpty {
      _ = keys.popLast()
      _ = keyEntries.popLast()
      transformed.removeLast()
      wordState = engine.pop(state: wordState)
      lastValidSnapshot = nil
      if transformed.isEmpty {
        wordState = .empty(config: config)
        keys = []
        keyEntries = []
        stopProcessing = false
        wasToggleCancelled = false
      } else if !wasToggleCancelled, transformed.allSatisfy(\.isASCII) {
        let rebuilt = transformed.reduce(TiengVietState.empty(config: config)) { $0.push($1) }
        if !rebuilt.needsRecovery && rebuilt.thanhPhanTieng.conLai.isEmpty {
          wordState = rebuilt
          keys = Array(transformed)
          keyEntries = keys.enumerated().map { KeyEntry(char: $1, role: .base(index: $0)) }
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
        transformed = prev.transformed
        lastTransformed = transformed
        stopProcessing = prev.stopProcessing
        wasToggleCancelled = prev.wasToggleCancelled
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

    // Save current state before mutation
    let snapshot = makeSnapshot()

    keys.append(char)
    lastTransformed = transformed

    if stopProcessing {
      keyEntries.append(KeyEntry(char: char, role: .base(index: wordState.chuKhongDau.count)))
      transformed.append(char)
      wordState = wordState.push(char)
      return
    }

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

class InputProcessor {
  struct AutoFixRecord {
    let ruleId: UUID?
    let originalWord: String
    let originalSnapshot: WordBuffer.Snapshot
    let replacedWord: String
    let boundaryChar: Character
    let timestamp: Date
  }

  static let newWordKeys: Set<Character> = Set("`!@#$%^&*()-=[]\\;',./~_+{}|:\"<>?")
  static let smartGlidePunctuation: Set<Character> = Set(",.!?;:")
  static let newWordTaskKeys: [TaskKey] = [.enter, .space, .tab]

  public var engine: TypingMethod
  public var typingMethod: TypingMethods
  var keyboardLayout: KeyboardLayout
  var replacementSender: ReplacementSender
  var selectionDetector: SelectionDetector
  var compatibilityPolicy: AppCompatibilityPolicy
  var smartHook: SmartTypingHook?
  var clock: () -> Date = Date.init
  public var activeApp = ""

  /// Word buffer manages the current word state
  var wordBuffer = WordBuffer()

  /// Most recent Space/punctuation Smart Glide fix, eligible for 1-Tap Undo on Backspace.
  private(set) var lastAutoFix: AutoFixRecord?

  /// How replacements are delivered to the active app.
  private(set) var sendingStrategy: SendingStrategy = .batch

  /// Whether the active app may show inline autocomplete (resolved once per app switch).
  private(set) var fixesAutocomplete = false

  // MARK: - Init & Configuration

  init(
    method: TypingMethods,
    keyboardLayout: KeyboardLayout = KeyboardUS(),
    replacementSender: ReplacementSender = KeyEventPoster(),
    selectionDetector: SelectionDetector = AccessibilitySelectionDetector(),
    compatibilityPolicy: AppCompatibilityPolicy = DefaultAppCompatibilityPolicy(),
    config: EngineConfig = EngineConfig()
  ) {
    typingMethod = method
    engine = typingMethod == .telex ? Telex() : VNI()
    wordBuffer.config = config
    self.keyboardLayout = keyboardLayout
    self.replacementSender = replacementSender
    self.selectionDetector = selectionDetector
    self.compatibilityPolicy = compatibilityPolicy
  }

  public func changeTypingMethod(newMethod: TypingMethods) {
    typingMethod = newMethod
    engine = typingMethod == .telex ? Telex() : VNI()
    newWord()
  }

  /// Applies new engine options (foreign consonants, tone placement, spelling check).
  public func changeEngineConfig(_ config: EngineConfig) {
    guard config != wordBuffer.config else { return }
    wordBuffer.config = config
    newWord()
  }

  public func changeActiveApp(_ app: String) {
    activeApp = app
    sendingStrategy = compatibilityPolicy.replacementStrategy(for: app)
    fixesAutocomplete = compatibilityPolicy.shouldFixAutocomplete(for: app)
    smartHook?.noteAppChanged()
    newWord()
  }

  // MARK: - Word Operations (delegate to WordBuffer)

  public func newWord(storePrevious: Bool = false) {
    if !storePrevious {
      lastAutoFix = nil
      smartHook?.noteHardReset()
    }
    wordBuffer.newWord(storePrevious: storePrevious)
    selectionDetector.invalidateCache()
  }

  public func pop() -> Replacement {
    return wordBuffer.pop(engine: engine)
  }

  public func push(char: Character) {
    wordBuffer.push(char: char, engine: engine)
  }

  // MARK: - Main Input Handler

  public func handleEvent(event: CGEvent) -> Unmanaged<CGEvent>? {
    let inputEvent = KeyboardInputEvent(event: event, keyboardLayout: keyboardLayout)
    return handleInputEvent(inputEvent) == .handled ? nil : Unmanaged.passUnretained(event)
  }

  func handleInputEvent(_ event: KeyboardInputEvent) -> InputEventResult {
    // Option+Backspace deletes the whole word: capture it before clearing the buffer.
    if event.optionPressed && !event.commandPressed && !event.controlPressed,
      keyboardLayout.mapTask(keyCode: event.keyCode) == .delete
    {
      if !wordBuffer.transformed.isEmpty {
        smartHook?.noteOptionBackspace(
          raw: String(wordBuffer.keys),
          output: wordBuffer.transformed,
          appBundleId: activeApp
        )
      }
      lastAutoFix = nil
      wordBuffer.newWord(storePrevious: false)
      selectionDetector.invalidateCache()
      return .passThrough
    }

    // Handle modifier keys (Cmd, Ctrl, Alt) - clear word buffer
    if event.hasBypassModifier {
      newWord()
      return .passThrough
    }

    // Dispatch based on key type
    if let taskKey = keyboardLayout.mapTask(keyCode: event.keyCode) {
      return handleTaskKey(taskKey)
    }

    // Prefer what the active layout really types; fall back to the US key map only when the
    // event carries no system information (synthetic input, tests).
    let newChar =
      event.resolvedFromSystem
      ? event.character
      : keyboardLayout.mapText(keyCode: event.keyCode, withShift: event.shifted)
    if let newChar {
      return handleTextChar(newChar)
    }

    // Anything else (Page Up/Down, Forward Delete, Insert, non-Latin input, ...) may move the
    // caret or change the text, so the current word can no longer be trusted.
    newWord()
    return .passThrough
  }

  // MARK: - Private Event Handlers

  private func handleTaskKey(_ taskKey: TaskKey) -> InputEventResult {
    if InputProcessor.newWordTaskKeys.contains(taskKey) {
      let boundary: Character =
        switch taskKey {
        case .space: " "
        case .enter: "\n"
        default: "\t"
        }
      if taskKey == .space, trySmartGlide(boundaryChar: boundary) {
        return .handled
      }
      if tryRestoreInvalidFinalWord(
        boundaryChar: boundary,
        appendBoundaryInReplacement: taskKey == .space
      ) {
        return taskKey == .space ? .handled : .passThrough
      }
      smartHook?.noteWordCommitted(
        raw: String(wordBuffer.keys),
        output: wordBuffer.transformed,
        boundary: boundary,
        appBundleId: activeApp
      )
      lastAutoFix = nil
      newWord(storePrevious: true)
    } else if taskKey == .delete {
      if let fix = lastAutoFix,
        wordBuffer.wordState.isBlank,
        clock().timeIntervalSince(fix.timestamp) <= 3.0
      {
        let revert = Replacement.diff(
          from: fix.replacedWord + String(fix.boundaryChar),
          to: fix.originalWord + String(fix.boundaryChar)
        )
        deliverReplacement(revert)
        wordBuffer.previousWord = fix.originalSnapshot
        lastAutoFix = nil
        if let ruleId = fix.ruleId {
          smartHook?.noteAutoUndone(ruleId: ruleId)
        }
        return .handled
      }

      lastAutoFix = nil
      let isRestoringPreviousWord =
        wordBuffer.wordState.isBlank && wordBuffer.willRestorePreviousWordOnPop
      smartHook?.noteBackspace(
        currentRaw: String(wordBuffer.keys),
        currentOutput: wordBuffer.transformed,
        isRestoringPreviousWord: isRestoringPreviousWord,
        appBundleId: activeApp
      )
      let replacement = pop()
      if !isRestoringPreviousWord && wordBuffer.wordState.isBlank && wordBuffer.keys.isEmpty {
        smartHook?.noteWordDeletedToEmpty(appBundleId: activeApp)
      }
      if !replacement.isEmpty {
        replacementSender.sendReplacement(replacement, strategy: sendingStrategy)
        return .handled
      }
    } else {
      // Arrows, Home/End, Escape and F-keys: the caret or focus may have moved.
      newWord()
    }
    return .passThrough
  }

  private func handleTextChar(_ newChar: Character) -> InputEventResult {
    // Check if this is a word-ending character (punctuation, etc.) BEFORE processing
    if InputProcessor.newWordKeys.contains(newChar) {
      if InputProcessor.smartGlidePunctuation.contains(newChar),
        trySmartGlide(boundaryChar: newChar)
      {
        return .handled
      }
      if tryRestoreInvalidFinalWord(
        boundaryChar: newChar,
        appendBoundaryInReplacement: true
      ) {
        return .handled
      }
      smartHook?.noteWordCommitted(
        raw: String(wordBuffer.keys),
        output: wordBuffer.transformed,
        boundary: newChar,
        appBundleId: activeApp
      )
      lastAutoFix = nil
      newWord(storePrevious: true)
      return .passThrough
    }

    lastAutoFix = nil
    push(char: newChar)
    if let toggle = wordBuffer.lastToggleToRaw {
      smartHook?.noteToggleToRaw(
        beforeRaw: toggle.beforeRaw,
        beforeOutput: toggle.beforeOutput,
        afterOutput: toggle.afterOutput
      )
    }

    let replacement = Replacement.diff(
      from: wordBuffer.lastTransformed, to: wordBuffer.transformed)

    // Nothing changed on screen (e.g. redundant horn key in "tuwow"): swallow without AX/poster work.
    if replacement.isEmpty {
      return .handled
    }

    // If the only change is the new character itself, let it pass through
    if replacement.deleteCount == 0 && replacement.insert == [newChar] {
      return .passThrough
    }

    deliverReplacement(replacement)
    return .handled
  }

  private func trySmartGlide(boundaryChar: Character) -> Bool {
    guard let hook = smartHook,
      hook.isSmartGlideEnabled,
      !wordBuffer.transformed.isEmpty
    else { return false }

    let prevWord = hook.contextPreviousWord(for: activeApp)
    guard
      let match = hook.matchRule(
        wordOutput: wordBuffer.transformed,
        rawKeys: String(wordBuffer.keys),
        appBundleId: activeApp,
        previousWord: prevWord
      )
    else { return false }

    let originalWord = wordBuffer.transformed
    let originalSnapshot = wordBuffer.makeSnapshot()
    let replacement = Replacement.diff(
      from: originalWord,
      to: match.replacementText + String(boundaryChar)
    )
    deliverReplacement(replacement)

    lastAutoFix = AutoFixRecord(
      ruleId: match.ruleId,
      originalWord: originalWord,
      originalSnapshot: originalSnapshot,
      replacedWord: match.replacementText,
      boundaryChar: boundaryChar,
      timestamp: clock()
    )
    hook.noteWordCommitted(
      raw: String(wordBuffer.keys),
      output: match.replacementText,
      boundary: boundaryChar,
      appBundleId: activeApp
    )
    if let ruleId = match.ruleId {
      hook.noteAutoApplied(ruleId: ruleId)
    }
    wordBuffer.newWord(storePrevious: true)
    selectionDetector.invalidateCache()
    return true
  }

  /// Auto-restores an unambiguously invalid final syllable back to its raw typed keys at a word
  /// boundary (Space, Enter, Tab, or punctuation).
  private func tryRestoreInvalidFinalWord(
    boundaryChar: Character,
    appendBoundaryInReplacement: Bool
  ) -> Bool {
    guard wordBuffer.config.spellingCheck,
      wordBuffer.config.restoreInvalidWordOnSpace,
      !wordBuffer.stopProcessing,
      !wordBuffer.wordState.isBlank,
      !(wordBuffer.wordState.circumflexOLocked
        && wordBuffer.wordState.thanhPhanTieng.phuAmCuoi.isEmpty)
    else { return false }

    let rawKeys = String(wordBuffer.keys)
    let originalWord = wordBuffer.transformed
    guard !rawKeys.isEmpty,
      rawKeys != originalWord,
      !TiengVietValidator.isValidFinalSyllable(wordBuffer.wordState)
    else { return false }

    let originalSnapshot = wordBuffer.makeSnapshot()
    let target = appendBoundaryInReplacement ? rawKeys + String(boundaryChar) : rawKeys
    let replacement = Replacement.diff(from: originalWord, to: target)
    deliverReplacement(replacement)

    if appendBoundaryInReplacement {
      lastAutoFix = AutoFixRecord(
        ruleId: nil,
        originalWord: originalWord,
        originalSnapshot: originalSnapshot,
        replacedWord: rawKeys,
        boundaryChar: boundaryChar,
        timestamp: clock()
      )
    } else {
      lastAutoFix = nil
    }

    wordBuffer.commitRestoredRawWord(rawKeys)
    smartHook?.noteWordCommitted(
      raw: rawKeys,
      output: rawKeys,
      boundary: boundaryChar,
      appBundleId: activeApp
    )
    selectionDetector.invalidateCache()
    return true
  }

  private func deliverReplacement(_ replacement: Replacement) {
    if fixesAutocomplete && selectionDetector.hasHighlightedText() {
      // For autocomplete-capable apps (browsers, etc.), use select-and-replace
      // only when there is highlighted text (checked through a short throttle)
      // typically inline autocomplete ghost text that backspace cannot reach.
      // Shift+Left extends the existing selection so the replacement covers both
      // the autocomplete text and the characters being modified.
      //
      // When there is no highlighted text (e.g. Google Docs canvas editor),
      // fall through to the backspace path below. Canvas-based web editors
      // ignore synthetic Shift+Left, so select-and-replace would leave the old
      // characters behind.
      replacementSender.sendSelectAndReplace(replacement, strategy: sendingStrategy)
      selectionDetector.invalidateCache()
    } else {
      replacementSender.sendReplacement(replacement, strategy: sendingStrategy)
    }
  }
}
