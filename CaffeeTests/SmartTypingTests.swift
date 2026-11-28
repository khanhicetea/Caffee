//
//  SmartTypingTests.swift
//  CaffeeTests
//

import Defaults
import Foundation
import XCTest

@testable import Caffee

final class SmartTypingTests: XCTestCase {

  private var tempDir: URL!

  override func setUp() {
    super.setUp()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("caffee-smart-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDown() {
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
    super.tearDown()
  }

  // MARK: - 1. Defaults & Opt-in Guarantees

  func testSmartLearningDefaultsToOff() {
    XCTAssertEqual(Defaults.Keys.smartLearningMode.defaultValue, .off)
  }

  // MARK: - 2. PrivacyGate & TypoClassifier

  func testClassifiesAdjacentFatFingerAndDropsContextForGarbageWord() {
    let event = CorrectionEvent(
      wrongRaw: "fgox",
      wrongOutput: "fgox",
      rightRaw: "gox",
      rightOutput: "gõ",
      gesture: .midWordBackspace,
      appBundleId: "com.tinyspeck.slackmacgap",
      previousWord: "tôi",
      isWordStartOfSentence: false,
      timestamp: Date()
    )
    let classified = TypoClassifier.classify(event, excludedApps: [])
    XCTAssertEqual(classified?.category, .adjacentKey)
    XCTAssertEqual(classified?.triggerOutput, "fgox")
    XCTAssertEqual(classified?.replacement, "gõ")
    XCTAssertNil(classified?.triggerRaw)
    // Selective Bigram: `fgox` is unambiguous garbage, so previous word is NOT stored.
    XCTAssertNil(classified?.previousWord)
  }

  func testClassifiesTranspositionsAndTelexOrderSlips() {
    let cugn = CorrectionEvent(
      wrongRaw: "cugn",
      wrongOutput: "cugn",
      rightRaw: "cungx",
      rightOutput: "cũng",
      gesture: .postSpaceBackspace,
      appBundleId: "com.apple.Notes",
      previousWord: "nhưng",
      isWordStartOfSentence: false,
      timestamp: Date()
    )
    let c1 = TypoClassifier.classify(cugn, excludedApps: [])
    XCTAssertEqual(c1?.category, .transposition)
    XCTAssertEqual(c1?.replacement, "cũng")
    XCTAssertNil(c1?.previousWord)

    let alf = CorrectionEvent(
      wrongRaw: "alf",
      wrongOutput: "alf",
      rightRaw: "laf",
      rightOutput: "là",
      gesture: .midWordBackspace,
      appBundleId: "com.apple.Notes",
      previousWord: "đó",
      isWordStartOfSentence: false,
      timestamp: Date()
    )
    let c2 = TypoClassifier.classify(alf, excludedApps: [])
    XCTAssertEqual(c2?.category, .transposition)

    let thfi = CorrectionEvent(
      wrongRaw: "thfi",
      wrongOutput: "thfi",
      rightRaw: "thif",
      rightOutput: "thì",
      gesture: .midWordBackspace,
      appBundleId: "com.apple.Notes",
      previousWord: "nếu",
      isWordStartOfSentence: false,
      timestamp: Date()
    )
    let c3 = TypoClassifier.classify(thfi, excludedApps: [])
    XCTAssertEqual(c3?.category, .telexOrder)
  }

  func testEngViDoubleKeyCancelKeepsSelectiveBigramContext() {
    let event = CorrectionEvent(
      wrongRaw: "is",
      wrongOutput: "í",
      rightRaw: "iss",
      rightOutput: "is",
      gesture: .doubleKeyCancel,
      appBundleId: "com.microsoft.VSCode",
      previousWord: "this",
      isWordStartOfSentence: false,
      timestamp: Date()
    )
    let classified = TypoClassifier.classify(event, excludedApps: [])
    XCTAssertEqual(classified?.category, .engViCancel)
    XCTAssertEqual(classified?.triggerOutput, "í")
    XCTAssertEqual(classified?.triggerRaw, "is")
    XCTAssertEqual(classified?.replacement, "is")
    XCTAssertEqual(classified?.previousWord, "this")
  }

  func testPrivacyGateRejectsSecretsProperNounsSemanticRewritesAndPasswordApps() {
    // 1. Mid-sentence proper noun rewrite ("Minh" -> "Hùng")
    let properNounEvent = CorrectionEvent(
      wrongRaw: "Minh",
      wrongOutput: "Minh",
      rightRaw: "Hungf",
      rightOutput: "Hùng",
      gesture: .optionBackspaceRewrite,
      appBundleId: "com.apple.mail",
      previousWord: "anh",
      isWordStartOfSentence: false,
      timestamp: Date()
    )
    XCTAssertNil(TypoClassifier.classify(properNounEvent, excludedApps: []))

    // 2. Semantic rewrite ("hôm" -> "mai")
    let semanticEvent = CorrectionEvent(
      wrongRaw: "hom",
      wrongOutput: "hôm",
      rightRaw: "mai",
      rightOutput: "mai",
      gesture: .postSpaceBackspace,
      appBundleId: "com.apple.Notes",
      previousWord: "ngày",
      isWordStartOfSentence: false,
      timestamp: Date()
    )
    XCTAssertNil(TypoClassifier.classify(semanticEvent, excludedApps: []))

    // 3. OTP / digits / email / camelCase token
    let otpEvent = CorrectionEvent(
      wrongRaw: "48291",
      wrongOutput: "48291",
      rightRaw: "48292",
      rightOutput: "48292",
      gesture: .midWordBackspace,
      appBundleId: "com.google.Chrome",
      previousWord: nil,
      isWordStartOfSentence: false,
      timestamp: Date()
    )
    XCTAssertNil(TypoClassifier.classify(otpEvent, excludedApps: []))

    XCTAssertFalse(PrivacyGate.isSafeWordToken("a@b.com"))
    XCTAssertFalse(PrivacyGate.isSafeWordToken("apiKeyToken"))
    XCTAssertNil(PrivacyGate.sanitizeContextWord("Minh", isPrevStartOfSentence: false))
    XCTAssertNil(PrivacyGate.sanitizeContextWord("12345", isPrevStartOfSentence: true))

    // 4. Built-in password manager & user-excluded apps
    let validLooking = CorrectionEvent(
      wrongRaw: "fgox",
      wrongOutput: "fgox",
      rightRaw: "gox",
      rightOutput: "gõ",
      gesture: .midWordBackspace,
      appBundleId: "com.1password.1password",
      previousWord: nil,
      isWordStartOfSentence: false,
      timestamp: Date()
    )
    XCTAssertNil(TypoClassifier.classify(validLooking, excludedApps: []))

    let userExcluded = CorrectionEvent(
      wrongRaw: "fgox",
      wrongOutput: "fgox",
      rightRaw: "gox",
      rightOutput: "gõ",
      gesture: .midWordBackspace,
      appBundleId: "com.example.private",
      previousWord: nil,
      isWordStartOfSentence: false,
      timestamp: Date()
    )
    XCTAssertNil(TypoClassifier.classify(userExcluded, excludedApps: ["com.example.private"]))
  }

  // MARK: - 3. CorrectionDetector (3 Pure Keystroke Gestures + 3s Context Window)

  func testDetectsAllThreePureKeystrokeGesturesAndContextWindow() {
    var now = Date(timeIntervalSince1970: 1_000_000)
    let detector = CorrectionDetector(clock: { now })
    let app = "com.apple.Notes"

    // Gesture A: Post-space backspace ("cugn " -> ⌫x3 -> "ng x ")
    _ = detector.noteWordCommitted(raw: "cugn", output: "cugn", boundary: " ", appBundleId: app)
    now.addTimeInterval(0.5)
    detector.noteBackspace(
      currentRaw: "", currentOutput: "", isRestoringPreviousWord: true, appBundleId: app)
    detector.noteBackspace(
      currentRaw: "cugn", currentOutput: "cugn", isRestoringPreviousWord: false, appBundleId: app)
    let postSpaceEvent = detector.noteWordCommitted(
      raw: "cungx", output: "cũng", boundary: " ", appBundleId: app)
    XCTAssertEqual(postSpaceEvent?.gesture, .postSpaceBackspace)
    XCTAssertEqual(postSpaceEvent?.wrongOutput, "cugn")
    XCTAssertEqual(postSpaceEvent?.rightOutput, "cũng")

    // Gesture B1: Partial mid-word backspace ("thfi" -> ⌫⌫ -> "if ")
    now.addTimeInterval(1.0)
    detector.noteBackspace(
      currentRaw: "thfi", currentOutput: "thfi", isRestoringPreviousWord: false, appBundleId: app)
    let midEvent = detector.noteWordCommitted(
      raw: "thif", output: "thì", boundary: " ", appBundleId: app)
    XCTAssertEqual(midEvent?.gesture, .midWordBackspace)
    XCTAssertEqual(midEvent?.wrongRaw, "thfi")
    XCTAssertEqual(midEvent?.rightOutput, "thì")

    // Gesture B2: Option+Backspace rewrite
    now.addTimeInterval(1.0)
    detector.noteOptionBackspace(raw: "fgox", output: "fgox", appBundleId: app)
    let optEvent = detector.noteWordCommitted(
      raw: "gox", output: "gõ", boundary: " ", appBundleId: app)
    XCTAssertEqual(optEvent?.gesture, .optionBackspaceRewrite)
    XCTAssertEqual(optEvent?.wrongOutput, "fgox")
    XCTAssertEqual(optEvent?.rightOutput, "gõ")

    // Gesture C: Double-key cancel within 3s ("this " -> 2s -> "iss ")
    _ = detector.noteWordCommitted(raw: "this", output: "this", boundary: " ", appBundleId: app)
    now.addTimeInterval(2.0)
    detector.noteToggleToRaw(beforeRaw: "is", beforeOutput: "í", afterOutput: "is")
    let cancelWithin3s = detector.noteWordCommitted(
      raw: "iss", output: "is", boundary: " ", appBundleId: app)
    XCTAssertEqual(cancelWithin3s?.gesture, .doubleKeyCancel)
    XCTAssertEqual(cancelWithin3s?.previousWord, "this")

    // Context window expires after >3s
    _ = detector.noteWordCommitted(raw: "this", output: "this", boundary: " ", appBundleId: app)
    now.addTimeInterval(3.5)
    detector.noteToggleToRaw(beforeRaw: "is", beforeOutput: "í", afterOutput: "is")
    let cancelAfter3s = detector.noteWordCommitted(
      raw: "iss", output: "is", boundary: " ", appBundleId: app)
    XCTAssertNil(cancelAfter3s?.previousWord)
  }

  // MARK: - 4. SmartGlide & 1-Tap Undo via InputProcessor

  func testSmartGlideOnlyRunsInSmartGlideModeAndPreservesCaseWithUndo() {
    let store = SmartLearningStore(databaseURL: tempDir.appendingPathComponent("glide.sqlite"))
    var now = Date(timeIntervalSince1970: 2_000_000)
    let controller = SmartTypingController(store: store, clock: { now })

    let fgoxRule = SmartRule(
      id: UUID(),
      triggerOutput: "fgox",
      triggerRaw: nil,
      replacement: "gõ",
      category: .adjacentKey,
      scope: .allApps,
      requiredPreviousWords: [],
      isEnabled: true,
      createdAt: now,
      appliedCount: 0,
      undoCount: 0
    )
    let isRule = SmartRule(
      id: UUID(),
      triggerOutput: "í",
      triggerRaw: "is",
      replacement: "is",
      category: .engViCancel,
      scope: .allApps,
      requiredPreviousWords: ["this"],
      isEnabled: true,
      createdAt: now,
      appliedCount: 0,
      undoCount: 0
    )
    let fixVSCodeRule = SmartRule(
      id: UUID(),
      triggerOutput: "fĩ",
      triggerRaw: "fix",
      replacement: "fix",
      category: .engViCancel,
      scope: .apps(["com.microsoft.VSCode"]),
      requiredPreviousWords: [],
      isEnabled: true,
      createdAt: now,
      appliedCount: 0,
      undoCount: 0
    )
    controller.replaceRules([fgoxRule, isRule, fixVSCodeRule])

    let sender = MockReplacementSender()
    let processor = InputProcessor(
      method: .telex,
      replacementSender: sender,
      selectionDetector: MockSelectionDetector(hasSelection: false),
      config: EngineConfig(allowForeignConsonants: true)
    )
    processor.smartHook = controller
    processor.clock = { now }
    processor.changeActiveApp("com.apple.Notes")

    func typeText(_ text: String) {
      for ch in text {
        if ch == " " {
          _ = processor.handleInputEvent(.keyCode(49))
        } else if ch == "<" {
          _ = processor.handleInputEvent(.keyCode(51))
        } else {
          var ev = KeyboardInputEvent.keyCode(0)
          ev.character = ch
          ev.resolvedFromSystem = true
          _ = processor.handleInputEvent(ev)
        }
      }
    }

    // 1. In .learnOnly mode, Space does NOT trigger Smart Glide.
    controller.updateSettings(mode: .learnOnly, excludedApps: [], engineConfig: EngineConfig())
    typeText("fgox ")
    XCTAssertTrue(sender.replacementCalls.isEmpty)

    // 2. In .smartGlide mode, `fgox ` -> `gõ `, `Fgox ` -> `Gõ `, `FGOX ` -> `GÕ `.
    controller.updateSettings(mode: .smartGlide, excludedApps: [], engineConfig: EngineConfig())
    sender.replacementCalls.removeAll()
    typeText("fgox ")
    XCTAssertEqual(sender.replacementCalls.last?.backspaceCount, 4)
    XCTAssertEqual(String(sender.replacementCalls.last?.diffChars ?? []), "gõ ")

    // Immediate 1-Tap Undo via Backspace within 3s restores "fgox "
    sender.replacementCalls.removeAll()
    now.addTimeInterval(0.6)
    typeText("<")
    XCTAssertEqual(sender.replacementCalls.last?.backspaceCount, 3)
    XCTAssertEqual(String(sender.replacementCalls.last?.diffChars ?? []), "fgox ")
    // Previous word snapshot was restored to "fgox"
    XCTAssertEqual(processor.wordBuffer.previousWord?.transformed, "fgox")

    // Case preservation
    sender.replacementCalls.removeAll()
    processor.newWord()
    typeText("Fgox ")
    XCTAssertEqual(String(sender.replacementCalls.last?.diffChars ?? []), "Gõ ")
    typeText("FGOX ")
    XCTAssertEqual(String(sender.replacementCalls.last?.diffChars ?? []), "GÕ ")

    // Punctuation trigger (e.g. "fgox.")
    sender.replacementCalls.removeAll()
    typeText("fgox.")
    XCTAssertEqual(sender.replacementCalls.last?.backspaceCount, 4)
    XCTAssertEqual(String(sender.replacementCalls.last?.diffChars ?? []), "gõ.")

    // 3. Selective Bigram Eng-Vi rule: "this is " -> auto-restored, "chú is " -> kept as "chú í "
    sender.replacementCalls.removeAll()
    processor.newWord()
    // Type "thiss " (double-s cancels sắc in Telex so "this" is committed as previousWord) then "is "
    typeText("thiss is ")
    // Last replacement should be replacing "í" (1 char) with "is "
    XCTAssertEqual(sender.replacementCalls.last?.backspaceCount, 1)
    XCTAssertEqual(String(sender.replacementCalls.last?.diffChars ?? []), "is ")

    sender.replacementCalls.removeAll()
    now.addTimeInterval(0.5)
    typeText("chus is ")
    // Note: "chus " -> "chú ", then "is " -> "í " (no Smart Glide replacement to "is ")
    XCTAssertNotEqual(String(sender.replacementCalls.last?.diffChars ?? []), "is ")

    // 4. App-scoped rule: `fix` only fires in VS Code, not in Notes
    sender.replacementCalls.removeAll()
    processor.newWord()
    typeText("fix ")
    XCTAssertEqual(String(sender.replacementCalls.last?.diffChars ?? []), "ĩ")

    processor.changeActiveApp("com.microsoft.VSCode")
    sender.replacementCalls.removeAll()
    typeText("fix ")
    XCTAssertEqual(sender.replacementCalls.last?.backspaceCount, 1)
    XCTAssertEqual(String(sender.replacementCalls.last?.diffChars ?? []), "ix ")
  }

  // MARK: - 5. SmartLearningStore (SQLite Daily Buckets & Privacy)

  func testSQLiteDailyBucketsSuggestionsPruningAndWipe() async throws {
    let dbURL = tempDir.appendingPathComponent("smart-test.sqlite")
    let store = SmartLearningStore(databaseURL: dbURL)

    let refDate = Date(timeIntervalSince1970: 1_795_000_000)
    let fiveDaysAgo = Calendar.current.date(byAdding: .day, value: -5, to: refDate)!
    let twentyDaysAgo = Calendar.current.date(byAdding: .day, value: -20, to: refDate)!
    let twoHundredDaysAgo = Calendar.current.date(byAdding: .day, value: -200, to: refDate)!

    let fgox = ClassifiedCorrection(
      triggerOutput: "fgox",
      triggerRaw: nil,
      replacement: "gõ",
      category: .adjacentKey,
      appBundleId: "com.tinyspeck.slackmacgap",
      previousWord: nil,
      confidence: 0.95
    )
    let isEngVi = ClassifiedCorrection(
      triggerOutput: "í",
      triggerRaw: "is",
      replacement: "is",
      category: .engViCancel,
      appBundleId: "com.microsoft.VSCode",
      previousWord: "this",
      confidence: 0.95
    )

    await store.record(fgox, on: refDate)
    await store.record(fgox, on: fiveDaysAgo)
    await store.record(isEngVi, on: twentyDaysAgo)
    await store.record(isEngVi, on: twoHundredDaysAgo)

    // File permissions should be owner-only (0600)
    let attrs = try FileManager.default.attributesOfItem(atPath: dbURL.path)
    let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
    XCTAssertEqual(perms, 0o600)

    // 7-day window sees only `fgox` (count 2)
    let weekSuggestions = await store.suggestions(
      windowDays: 7, minCount: 2, referenceDate: refDate)
    XCTAssertEqual(weekSuggestions.map(\.triggerOutput), ["fgox"])
    XCTAssertEqual(weekSuggestions.first?.distinctDays, 2)

    // 30-day window sees `fgox` (count 2), not `isEngVi` (only 1 within 30d)
    let monthSuggestions = await store.suggestions(
      windowDays: 30, minCount: 2, referenceDate: refDate)
    XCTAssertEqual(monthSuggestions.map(\.triggerOutput), ["fgox"])

    // 365-day window sees both `fgox` and `isEngVi` (with Selective Bigram context "this")
    let yearSuggestions = await store.suggestions(
      windowDays: 365, minCount: 2, referenceDate: refDate)
    XCTAssertEqual(Set(yearSuggestions.map(\.triggerOutput)), Set(["fgox", "í"]))
    let engViSug = yearSuggestions.first { $0.triggerOutput == "í" }
    XCTAssertEqual(engViSug?.topPreviousWords, ["this"])

    // Approving `fgox` removes it from suggestions
    let approved = SmartRule(
      id: UUID(),
      triggerOutput: "fgox",
      triggerRaw: nil,
      replacement: "gõ",
      category: .adjacentKey,
      scope: .allApps,
      requiredPreviousWords: [],
      isEnabled: true,
      createdAt: refDate,
      appliedCount: 0,
      undoCount: 0
    )
    await store.saveRule(approved)
    let afterApprove = await store.suggestions(windowDays: 365, minCount: 2, referenceDate: refDate)
    XCTAssertEqual(afterApprove.map(\.triggerOutput), ["í"])

    // Pruning with retention 90 days drops the 200-day-old bucket
    await store.pruneExpired(retentionDays: 90, referenceDate: refDate)
    let bucketsAfterPrune = await store.fetchRecentBuckets(limit: 50)
    XCTAssertEqual(bucketsAfterPrune.count, 3)

    // Wipe observations keeps approved rules
    await store.wipeObservations()
    let bucketsAfterWipeObs = await store.fetchRecentBuckets(limit: 50)
    let rulesAfterWipeObs = await store.fetchRules()
    XCTAssertTrue(bucketsAfterWipeObs.isEmpty)
    XCTAssertEqual(rulesAfterWipeObs.count, 1)

    // Wipe everything clears rules too
    await store.wipeEverything()
    let rulesAfterWipeAll = await store.fetchRules()
    XCTAssertTrue(rulesAfterWipeAll.isEmpty)
  }

  // MARK: - 6. Telex Early-Tone Rescue & Raw-Telex Guard

  func testTelexEarlyToneRescueAndUndo() {
    let store = SmartLearningStore(databaseURL: tempDir.appendingPathComponent("early-tone.sqlite"))
    var now = Date(timeIntervalSince1970: 3_000_000)
    let controller = SmartTypingController(store: store, clock: { now })
    controller.updateSettings(
      mode: .smartGlide,
      excludedApps: [],
      engineConfig: EngineConfig(allowForeignConsonants: true),
      autoFixTelexToneOrder: true,
      typingMethod: .telex
    )

    let sender = MockReplacementSender()
    let processor = InputProcessor(
      method: .telex,
      replacementSender: sender,
      selectionDetector: MockSelectionDetector(hasSelection: false),
      config: EngineConfig(allowForeignConsonants: true)
    )
    processor.smartHook = controller
    processor.clock = { now }
    processor.changeActiveApp("com.apple.Notes")

    func typeText(_ text: String) {
      for ch in text {
        if ch == " " {
          _ = processor.handleInputEvent(.keyCode(49))
        } else if ch == "<" {
          _ = processor.handleInputEvent(.keyCode(51))
        } else {
          var ev = KeyboardInputEvent.keyCode(0)
          ev.character = ch
          ev.resolvedFromSystem = true
          _ = processor.handleInputEvent(ev)
        }
      }
    }

    // `lfa ` -> `là ` (keeps shared prefix "l") and 1-Tap Backspace Undo restores `lfa `
    typeText("lfa ")
    XCTAssertEqual(sender.replacementCalls.last?.backspaceCount, 2)
    XCTAssertEqual(String(sender.replacementCalls.last?.diffChars ?? []), "à ")

    sender.replacementCalls.removeAll()
    now.addTimeInterval(0.5)
    typeText("<")
    XCTAssertEqual(sender.replacementCalls.last?.backspaceCount, 2)
    XCTAssertEqual(String(sender.replacementCalls.last?.diffChars ?? []), "fa ")

    // `thfi ` -> `thì ` (keeps shared prefix "th"), `Lfa ` -> `Là ` (keeps shared prefix "L")
    processor.newWord()
    sender.replacementCalls.removeAll()
    typeText("thfi ")
    XCTAssertEqual(sender.replacementCalls.last?.backspaceCount, 2)
    XCTAssertEqual(String(sender.replacementCalls.last?.diffChars ?? []), "ì ")

    sender.replacementCalls.removeAll()
    typeText("Lfa ")
    XCTAssertEqual(sender.replacementCalls.last?.backspaceCount, 2)
    XCTAssertEqual(String(sender.replacementCalls.last?.diffChars ?? []), "à ")

    // ALL-CAPS acronyms and English words must NOT be altered on Space
    for word in [
      "MFA", "from", "flag", "file", "json", "xcode", "string", "class", "text", "next", "tsx",
      "css",
    ] {
      processor.newWord()
      typeText(word)
      sender.replacementCalls.removeAll()
      typeText(" ")
      XCTAssertTrue(
        sender.replacementCalls.isEmpty,
        "Unexpected Smart Glide replacement for \(word): \(sender.replacementCalls)")
    }
  }

  func testClassifierNeverSuggestsRawTelexTarget() async {
    let directEvent = CorrectionEvent(
      wrongRaw: "lfa",
      wrongOutput: "lfa",
      rightRaw: "laf",
      rightOutput: "laf",
      gesture: .postSpaceBackspace,
      appBundleId: "com.apple.Notes",
      previousWord: nil,
      isWordStartOfSentence: false,
      timestamp: Date()
    )
    let classified = TypoClassifier.classify(directEvent, excludedApps: [])
    XCTAssertEqual(classified?.triggerOutput, "lfa")
    XCTAssertEqual(classified?.replacement, "là")

    // End-to-end: typing `lfa ` then `⌫⌫af ` in .learnOnly mode now fixes to `là` and logs `là`.
    let dbURL = tempDir.appendingPathComponent("raw-guard.sqlite")
    let store = SmartLearningStore(databaseURL: dbURL)
    let controller = SmartTypingController(store: store)
    controller.updateSettings(
      mode: .learnOnly,
      excludedApps: [],
      engineConfig: EngineConfig(allowForeignConsonants: true),
      autoFixTelexToneOrder: true,
      typingMethod: .telex
    )

    let sender = MockReplacementSender()
    let processor = InputProcessor(
      method: .telex,
      replacementSender: sender,
      selectionDetector: MockSelectionDetector(hasSelection: false),
      config: EngineConfig(allowForeignConsonants: true)
    )
    processor.smartHook = controller
    processor.changeActiveApp("com.apple.Notes")

    for ch in "lfa <<<af " {
      if ch == " " {
        _ = processor.handleInputEvent(.keyCode(49))
      } else if ch == "<" {
        _ = processor.handleInputEvent(.keyCode(51))
      } else {
        var ev = KeyboardInputEvent.keyCode(0)
        ev.character = ch
        ev.resolvedFromSystem = true
        _ = processor.handleInputEvent(ev)
      }
    }

    // Give the background utility task a brief moment to flush the bucket to SQLite.
    try? await Task.sleep(for: .milliseconds(250))
    let buckets = await store.fetchRecentBuckets(limit: 10)
    XCTAssertEqual(buckets.first?.triggerOutput, "lfa")
    XCTAssertEqual(buckets.first?.replacement, "là")
  }
}
