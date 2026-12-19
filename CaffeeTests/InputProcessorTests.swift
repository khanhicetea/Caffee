//
//  InputProcessorTests.swift
//  CaffeeTests
//

import ApplicationServices
import CoreGraphics
import XCTest
import os

@testable import Caffee

@MainActor
final class InputProcessorTests: XCTestCase {

  func testRealKeysQueueBehindPendingSyntheticOutput() throws {
    var busy = true
    var reposted: [Int64] = []
    let processor = InputProcessor(
      method: .telex,
      replacementSender: MockReplacementSender(),
      selectionDetector: MockSelectionDetector(hasSelection: false)
    )
    let hook = EventHook(
      inputProcessor: processor,
      secureInputChecker: { false },
      isOutputBusy: { busy },
      repostEvent: { reposted.append($0.getIntegerValueField(.keyboardEventKeycode)) }
    )
    hook.setEnabled(true)

    // While a replacement is still being typed out, a plain letter must be swallowed and
    // re-posted behind it rather than overtaking it.
    XCTAssertNil(hook.handleEvent(type: .keyDown, event: try hardwareKey(0)))
    XCTAssertEqual(reposted, [0])

    // Once the queue is empty, keys pass straight through again.
    busy = false
    let direct = hook.handleEvent(type: .keyDown, event: try hardwareKey(11))
    XCTAssertNotNil(direct)
    XCTAssertEqual(reposted, [0])
  }

  func testSyntheticEventTagIsRecognised() throws {
    let event = try hardwareKey(0)
    XCTAssertFalse(KeyEventPoster.isSynthetic(event))
    KeyEventPoster.tag(event)
    XCTAssertTrue(KeyEventPoster.isSynthetic(event))
  }

  func testUnicodeChunksNeverExceedLimitAndKeepCharacters() {
    let text = String(repeating: "ế", count: 45)
    let chunks = KeyEventPoster.unicodeChunks(of: text, limit: 20)
    XCTAssertEqual(chunks.map(\.count), [20, 20, 5])
    XCTAssertEqual(String(utf16CodeUnits: chunks.flatMap { $0 }, count: 45), text)
  }

  func testNonTextKeysResetTheCurrentWord() {
    for code: Int64 in [53 /* Esc */, 116 /* PgUp */, 117 /* Fwd Delete */, 122 /* F1 */] {
      let processor = InputProcessor(
        method: .telex,
        replacementSender: MockReplacementSender(),
        selectionDetector: MockSelectionDetector(hasSelection: false)
      )
      processor.push(char: "v")
      processor.push(char: "i")
      XCTAssertEqual(processor.handleInputEvent(.keyCode(code)), .passThrough)
      XCTAssertTrue(processor.wordBuffer.keys.isEmpty, "key \(code) should reset the word")
    }
  }

  func testSystemResolvedCharacterOverridesUSKeyMap() {
    let sender = MockReplacementSender()
    let processor = InputProcessor(
      method: .telex,
      replacementSender: sender,
      selectionDetector: MockSelectionDetector(hasSelection: false)
    )
    // Dvorak: the physical "S" key (code 1) types "o".
    var event = KeyboardInputEvent.keyCode(1)
    event.character = "o"
    event.resolvedFromSystem = true
    _ = processor.handleInputEvent(event)
    XCTAssertEqual(processor.wordBuffer.keys, ["o"])

    // A non-Latin layout produces no ASCII character: never guess one from the US map.
    var cyrillic = KeyboardInputEvent.keyCode(0)
    cyrillic.resolvedFromSystem = true
    XCTAssertEqual(processor.handleInputEvent(cyrillic), .passThrough)
    XCTAssertTrue(processor.wordBuffer.keys.isEmpty)
  }

  func testInputProcessorRecoveryRollback() throws {
    let inputProcessor = InputProcessor(method: .telex)

    // Type "hồ" (hoof)
    inputProcessor.push(char: "h")
    inputProcessor.push(char: "o")
    inputProcessor.push(char: "o")
    inputProcessor.push(char: "f")
    XCTAssertEqual(inputProcessor.wordBuffer.transformed, "hồ")
    XCTAssertFalse(inputProcessor.wordBuffer.stopProcessing)

    // Type "b" -> triggers recovery
    inputProcessor.push(char: "b")
    XCTAssertTrue(inputProcessor.wordBuffer.stopProcessing)
    XCTAssertEqual(inputProcessor.wordBuffer.transformed, "hoofb")

    // Backspace
    let replacement = inputProcessor.pop()
    let numBackspaces = replacement.deleteCount
    let diffChars = replacement.insert

    // "hoofb" and "hồ" share "h"
    // "hoofb" is ["h", "o", "o", "f", "b"] (5 chars)
    // "hồ" is ["h", "ồ"] (2 chars)
    // Common prefix "h" (1 char)
    // Backspaces: 5 - 1 = 4
    XCTAssertEqual(numBackspaces, 4, "numBackspaces should be 4")
    XCTAssertEqual(String(diffChars), "ồ", "diffChars should be ồ")
    XCTAssertEqual(inputProcessor.wordBuffer.transformed, "hồ", "transformed should be hồ")
    XCTAssertFalse(inputProcessor.wordBuffer.stopProcessing, "stopProcessing should be false")
  }

  func testTelexToneRemovalZAndDoubleZ() {
    let inputProcessor = InputProcessor(method: .telex)
    for ch in "hoof" { inputProcessor.push(char: ch) }
    XCTAssertEqual(inputProcessor.wordBuffer.transformed, "hồ")

    // z removes tone while keeping circumflex
    inputProcessor.push(char: "z")
    XCTAssertEqual(inputProcessor.wordBuffer.transformed, "hô")
    XCTAssertFalse(inputProcessor.wordBuffer.stopProcessing)

    // Second z immediately cancels and emits literal z
    inputProcessor.push(char: "z")
    XCTAssertEqual(inputProcessor.wordBuffer.transformed, "hôz")
    XCTAssertTrue(inputProcessor.wordBuffer.stopProcessing)
    XCTAssertTrue(inputProcessor.wordBuffer.wasToggleCancelled)
    XCTAssertEqual(inputProcessor.wordBuffer.lastToggleToRaw?.afterOutput, "hôz")
  }

  func testMouseDownAndFlagsChangedQueueBehindPendingOutput() throws {
    var busy = true
    var repostedTypes: [CGEventType] = []
    let processor = InputProcessor(
      method: .telex,
      replacementSender: MockReplacementSender(),
      selectionDetector: MockSelectionDetector(hasSelection: false)
    )
    let hook = EventHook(
      inputProcessor: processor,
      secureInputChecker: { false },
      isOutputBusy: { busy },
      repostEvent: { repostedTypes.append($0.type) }
    )
    hook.setEnabled(true)
    processor.push(char: "a")

    let mouseDown = try XCTUnwrap(
      CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero,
        mouseButton: .left))
    let flagsChanged = try XCTUnwrap(CGEvent(source: nil))
    flagsChanged.type = .flagsChanged

    XCTAssertNil(hook.handleEvent(type: .leftMouseDown, event: mouseDown))
    XCTAssertTrue(processor.wordBuffer.keys.isEmpty)
    XCTAssertNil(hook.handleEvent(type: .flagsChanged, event: flagsChanged))
    XCTAssertEqual(repostedTypes, [.leftMouseDown, .flagsChanged])

    busy = false
    XCTAssertNotNil(hook.handleEvent(type: .leftMouseDown, event: mouseDown))
    XCTAssertNotNil(hook.handleEvent(type: .flagsChanged, event: flagsChanged))
    withExtendedLifetime((mouseDown, flagsChanged)) {}
  }

  func testEmptyReplacementShortCircuitsWithoutSelectionCheckOrSend() {
    final class CountingSelectionDetector: SelectionDetector {
      var calls = 0
      func hasHighlightedText() -> Bool {
        calls += 1
        return true
      }
      func invalidateCache() {}
    }

    let sender = MockReplacementSender()
    let detector = CountingSelectionDetector()
    let processor = InputProcessor(
      method: .telex,
      replacementSender: sender,
      selectionDetector: detector
    )
    // Chrome enables fixesAutocomplete; typing "tuwow" produces an empty replacement on the 2nd "w".
    processor.changeActiveApp("com.google.Chrome")
    for ch in Array("tuwo") {
      var ev = KeyboardInputEvent.keyCode(0)
      ev.resolvedFromSystem = true
      ev.character = ch
      _ = processor.handleInputEvent(ev)
    }
    let callsBefore = detector.calls
    let sendsBefore = sender.replacementCalls.count + sender.selectAndReplaceCalls.count

    var secondW = KeyboardInputEvent.keyCode(13)
    secondW.resolvedFromSystem = true
    secondW.character = "w"
    XCTAssertEqual(processor.handleInputEvent(secondW), .handled)
    XCTAssertEqual(processor.wordBuffer.transformed, "tươ")
    XCTAssertEqual(detector.calls, callsBefore)
    XCTAssertEqual(sender.replacementCalls.count + sender.selectAndReplaceCalls.count, sendsBefore)
  }

  func testDeadKeyCGEventDoesNotFallBackToUSMap() throws {
    let processor = InputProcessor(
      method: .telex,
      replacementSender: MockReplacementSender(),
      selectionDetector: MockSelectionDetector(hasSelection: false)
    )
    processor.push(char: "a")

    // Simulate a dead key: keyCode 0 ("a" on US layout) with 0-length Unicode string from the system.
    let deadKey = try XCTUnwrap(CGEvent(source: nil))
    deadKey.type = .keyDown
    deadKey.setIntegerValueField(.keyboardEventKeycode, value: 0)

    let inputEvent = KeyboardInputEvent(event: deadKey, keyboardLayout: KeyboardUS())
    XCTAssertTrue(inputEvent.resolvedFromSystem)
    XCTAssertNil(inputEvent.character)

    XCTAssertEqual(processor.handleInputEvent(inputEvent), .passThrough)
    XCTAssertTrue(processor.wordBuffer.keys.isEmpty)
    withExtendedLifetime(deadKey) {}
  }

  func testChangeActiveAppResetsWordBuffer() {
    let processor = InputProcessor(method: .telex)
    processor.push(char: "v")
    processor.push(char: "i")
    processor.changeActiveApp("com.apple.Notes")
    XCTAssertTrue(processor.wordBuffer.keys.isEmpty)
  }

  // MARK: - Phase 2: Commit-Time Restore & Multi-Word History

  private func feedChar(_ ch: Character, to processor: InputProcessor) -> InputEventResult {
    switch ch {
    case " ": return processor.handleInputEvent(.keyCode(49))
    case "\n": return processor.handleInputEvent(.keyCode(36))
    case "\t": return processor.handleInputEvent(.keyCode(48))
    case "<": return processor.handleInputEvent(.keyCode(51))
    default:
      var ev = KeyboardInputEvent.keyCode(0)
      ev.character = ch
      ev.resolvedFromSystem = true
      return processor.handleInputEvent(ev)
    }
  }

  func testCommitTimeRestoreEnterAndTabReturnPassThrough() {
    let sender = MockReplacementSender()
    let processor = InputProcessor(
      method: .telex,
      replacementSender: sender,
      selectionDetector: MockSelectionDetector(hasSelection: false)
    )
    var screen: [Character] = []
    func send(_ ch: Character) -> InputEventResult {
      let before = sender.replacementCalls.count
      let result = feedChar(ch, to: processor)
      for call in sender.replacementCalls[before...] {
        screen.removeLast(min(call.backspaceCount, screen.count))
        screen.append(contentsOf: call.diffChars)
      }
      if result == .passThrough {
        if ch == "<" { _ = screen.popLast() } else { screen.append(ch) }
      }
      return result
    }

    for ch in "user" { _ = send(ch) }
    XCTAssertEqual(String(screen), "ủe")
    XCTAssertEqual(send("\n"), .passThrough)
    XCTAssertEqual(String(screen), "user\n")
    XCTAssertNil(processor.lastAutoFix)
    XCTAssertEqual(processor.wordBuffer.previousWord?.transformed, "user")
    XCTAssertEqual(processor.wordBuffer.previousWord?.stopProcessing, true)

    for ch in "root" { _ = send(ch) }
    XCTAssertEqual(String(screen), "user\nrôt")
    XCTAssertEqual(send("\t"), .passThrough)
    XCTAssertEqual(String(screen), "user\nroot\t")
    XCTAssertNil(processor.lastAutoFix)
    XCTAssertEqual(processor.wordBuffer.previousWord?.transformed, "root")
  }

  func testCommitTimeRestoreOneTapBackspaceUndoWithin3Seconds() {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    let sender = MockReplacementSender()
    let processor = InputProcessor(
      method: .telex,
      replacementSender: sender,
      selectionDetector: MockSelectionDetector(hasSelection: false)
    )
    processor.clock = { now }
    var screen: [Character] = []

    func send(_ ch: Character) -> InputEventResult {
      let before = sender.replacementCalls.count
      let result = feedChar(ch, to: processor)
      for call in sender.replacementCalls[before...] {
        screen.removeLast(min(call.backspaceCount, screen.count))
        screen.append(contentsOf: call.diffChars)
      }
      if result == .passThrough {
        if ch == "<" { _ = screen.popLast() } else { screen.append(ch) }
      }
      return result
    }

    // 1. Space triggers commit-time restore (`ủe` -> `user `), 1-tap Backspace within 3s reverts to `ủe `
    for ch in "user" { _ = send(ch) }
    XCTAssertEqual(String(screen), "ủe")
    XCTAssertEqual(send(" "), .handled)
    XCTAssertEqual(String(screen), "user ")
    XCTAssertNotNil(processor.lastAutoFix)
    XCTAssertNil(processor.lastAutoFix?.ruleId)

    now.addTimeInterval(1.0)
    XCTAssertEqual(send("<"), .handled)
    XCTAssertEqual(String(screen), "ủe ")
    XCTAssertNil(processor.lastAutoFix)
    XCTAssertEqual(processor.wordBuffer.previousWord?.transformed, "ủe")

    // A second Backspace deletes the space and restores "ủe" into the buffer
    XCTAssertEqual(send("<"), .passThrough)
    XCTAssertEqual(String(screen), "ủe")
    XCTAssertEqual(processor.wordBuffer.transformed, "ủe")

    // 2. Punctuation commit-time restore + 1-tap undo within 3s
    processor.newWord()
    screen.removeAll()
    for ch in "more" { _ = send(ch) }
    XCTAssertEqual(String(screen), "mỏe")
    XCTAssertEqual(send(","), .handled)
    XCTAssertEqual(String(screen), "more,")
    now.addTimeInterval(0.5)
    XCTAssertEqual(send("<"), .handled)
    XCTAssertEqual(String(screen), "mỏe,")

    // 3. After > 3s, Backspace does NOT revert; it deletes the space and restores raw "more"
    processor.newWord()
    screen.removeAll()
    for ch in "more" { _ = send(ch) }
    XCTAssertEqual(send(" "), .handled)
    XCTAssertEqual(String(screen), "more ")
    now.addTimeInterval(3.5)
    XCTAssertEqual(send("<"), .passThrough)
    XCTAssertEqual(String(screen), "more")
    XCTAssertEqual(processor.wordBuffer.transformed, "more")
    XCTAssertTrue(processor.wordBuffer.stopProcessing)
  }

  func testMultiWordHistoryCapacityHardResetAndSeparatorTracking() {
    let processor = InputProcessor(
      method: .telex,
      replacementSender: MockReplacementSender(),
      selectionDetector: MockSelectionDetector(hasSelection: false)
    )

    // Capacity cap (8 words): push 10 words, oldest 2 are evicted
    let words = ["m1", "m2", "m3", "m4", "m5", "m6", "m7", "m8", "m9", "m0"]
    for word in words {
      for ch in word { _ = feedChar(ch, to: processor) }
      _ = feedChar(" ", to: processor)
    }
    XCTAssertEqual(processor.wordBuffer.previousWords.count, WordBuffer.maxPreviousWords)
    XCTAssertEqual(
      processor.wordBuffer.previousWords.map(\.snapshot.transformed),
      Array(words.dropFirst(2)))

    // Hard reset (Left arrow keyCode 123) wipes the entire history stack
    XCTAssertEqual(processor.handleInputEvent(.keyCode(123)), .passThrough)
    XCTAssertTrue(processor.wordBuffer.previousWords.isEmpty)
    XCTAssertNil(processor.wordBuffer.previousWord)

    // Separator tracking: "chào, " has trailingSeparators == 2
    for ch in "chaof, " { _ = feedChar(ch, to: processor) }
    XCTAssertEqual(processor.wordBuffer.previousWords.count, 1)
    XCTAssertEqual(processor.wordBuffer.previousWords.last?.trailingSeparators, 2)
    XCTAssertFalse(processor.wordBuffer.willRestorePreviousWordOnPop)

    // 1st Backspace consumes the space -> trailingSeparators == 1, now next Backspace will restore
    _ = feedChar("<", to: processor)
    XCTAssertTrue(processor.wordBuffer.wordState.isBlank)
    XCTAssertEqual(processor.wordBuffer.previousWords.last?.trailingSeparators, 1)
    XCTAssertTrue(processor.wordBuffer.willRestorePreviousWordOnPop)

    // 2nd Backspace consumes the comma and restores "chào"
    _ = feedChar("<", to: processor)
    XCTAssertEqual(processor.wordBuffer.transformed, "chào")
    XCTAssertTrue(processor.wordBuffer.previousWords.isEmpty)
    XCTAssertFalse(processor.wordBuffer.willRestorePreviousWordOnPop)

    // Huge whitespace (> maxTrailingSeparators) clears stale history cleanly
    for ch in "xin" { _ = feedChar(ch, to: processor) }
    for _ in 0..<(WordBuffer.maxTrailingSeparators + 1) {
      _ = feedChar(" ", to: processor)
    }
    XCTAssertTrue(processor.wordBuffer.previousWords.isEmpty)
  }

  // MARK: - Phase 3: Raw-Mode Bounded Buffer, SelectionDetector Cache & KeyEventPoster

  func testWordBufferLongRawTokenIsBoundedAndStaysPassThrough() {
    let sender = MockReplacementSender()
    let processor = InputProcessor(
      method: .telex,
      replacementSender: sender,
      selectionDetector: MockSelectionDetector(hasSelection: false)
    )

    // Enter recovery early ("https..."), then stream 200 more characters (like a long token/hash)
    let token = "https" + String(repeating: "abc123XYZ", count: 25)
    var passThroughCountAfterRecovery = 0
    for (idx, ch) in token.enumerated() {
      let result = feedChar(ch, to: processor)
      if idx >= 5 {
        XCTAssertEqual(result, .passThrough, "Raw overflow char #\(idx) must pass through")
        passThroughCountAfterRecovery += 1
      }
      XCTAssertLessThanOrEqual(
        processor.wordBuffer.transformed.count, WordBuffer.maxRawBufferLength)
      XCTAssertLessThanOrEqual(processor.wordBuffer.keys.count, WordBuffer.maxRawBufferLength)
    }
    XCTAssertGreaterThan(passThroughCountAfterRecovery, 150)
    XCTAssertTrue(processor.wordBuffer.stopProcessing)
    XCTAssertTrue(processor.wordBuffer.rawOverflow)
    XCTAssertEqual(processor.wordBuffer.transformed.count, WordBuffer.maxRawBufferLength)
    XCTAssertTrue(sender.replacementCalls.isEmpty)

    // Backspace in overflowed raw mode lets OS delete 1 char cleanly and stays in raw mode
    let beforeLen = processor.wordBuffer.transformed.count
    XCTAssertEqual(feedChar("<", to: processor), .passThrough)
    XCTAssertEqual(processor.wordBuffer.transformed.count, beforeLen - 1)
    XCTAssertTrue(processor.wordBuffer.stopProcessing)
    XCTAssertTrue(processor.wordBuffer.rawOverflow)

    // Next word resets rawOverflow cleanly
    XCTAssertEqual(feedChar(" ", to: processor), .passThrough)
    XCTAssertFalse(processor.wordBuffer.rawOverflow)
    XCTAssertFalse(processor.wordBuffer.stopProcessing)
  }

  func testAccessibilitySelectionDetectorCacheAndNonTextRoleSkip() {
    let nowLock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
    let ipcCalls = OSAllocatedUnfairLock(initialState: 0)
    let fallbackValue = OSAllocatedUnfairLock(initialState: true)

    let detector = AccessibilitySelectionDetector(
      highlightedTextThrottle: 0.05,
      clock: { nowLock.withLock { $0 } },
      fallbackChecker: { _ in
        ipcCalls.withLock { $0 += 1 }
        return fallbackValue.withLock { $0 }
      }
    )

    // 1. Fallback mode (observer inactive): caches within throttle window, re-queries after expiry
    XCTAssertTrue(detector.hasHighlightedText())
    XCTAssertEqual(ipcCalls.withLock { $0 }, 1)
    XCTAssertTrue(detector.hasHighlightedText())
    XCTAssertEqual(ipcCalls.withLock { $0 }, 1)

    nowLock.withLock { $0.addTimeInterval(0.06) }
    fallbackValue.withLock { $0 = false }
    XCTAssertFalse(detector.hasHighlightedText())
    XCTAssertEqual(ipcCalls.withLock { $0 }, 2)

    // invalidateCache() forces immediate fallback refresh
    fallbackValue.withLock { $0 = true }
    detector.invalidateCache()
    XCTAssertTrue(detector.hasHighlightedText())
    XCTAssertEqual(ipcCalls.withLock { $0 }, 3)

    // 2. Observer active + populated: 0 IPC even after throttle expiry
    detector.updateObservedStateForTesting(
      observerActive: true, observerPopulated: true, focusedRole: kAXTextFieldRole,
      highlighted: true)
    nowLock.withLock { $0.addTimeInterval(10.0) }
    XCTAssertTrue(detector.hasHighlightedText())
    XCTAssertEqual(ipcCalls.withLock { $0 }, 3)

    // invalidateCache() clears stale highlighted=true without triggering IPC
    detector.invalidateCache()
    XCTAssertFalse(detector.hasHighlightedText())
    XCTAssertEqual(ipcCalls.withLock { $0 }, 3)

    detector.updateObservedStateForTesting(
      observerActive: true, observerPopulated: true, focusedRole: kAXTextFieldRole,
      highlighted: false)
    XCTAssertFalse(detector.hasHighlightedText())
    XCTAssertEqual(ipcCalls.withLock { $0 }, 3)

    // 3. Non-text focused role skips IPC and always returns false even when observer inactive
    detector.updateObservedStateForTesting(
      observerActive: false, observerPopulated: false, focusedRole: kAXButtonRole,
      highlighted: true)
    nowLock.withLock { $0.addTimeInterval(10.0) }
    XCTAssertFalse(detector.hasHighlightedText())
    XCTAssertEqual(ipcCalls.withLock { $0 }, 3)
  }

  func testKeyEventPosterReusesSharedEventSourceAndChunksSurrogatePairs() {
    let poster = KeyEventPoster()
    let first = poster.sharedEventSource()
    let second = poster.sharedEventSource()
    XCTAssertNotNil(first)
    XCTAssertTrue(first === second, "KeyEventPoster should reuse one CGEventSource instance")

    // Surrogate pair (emoji = 2 UTF-16 units) must never be split across chunks
    let emojiText = String(repeating: "😀", count: 11)  // 22 UTF-16 units
    let chunks = KeyEventPoster.unicodeChunks(of: emojiText, limit: 20)
    XCTAssertEqual(chunks.map(\.count), [20, 2])
    XCTAssertEqual(String(utf16CodeUnits: chunks.flatMap { $0 }, count: 22), emojiText)
  }
}
