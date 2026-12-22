//
//  EnglishTelexAutoFixTests.swift
//  CaffeeTests
//

import Defaults
import Foundation
import XCTest

@testable import Caffee

final class EnglishTelexAutoFixTests: XCTestCase {

  private var tempDir: URL!

  override func setUp() {
    super.setUp()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("caffee-en-telex-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDown() {
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
    super.tearDown()
  }

  // MARK: - Helpers

  private func loadBundledLM(file: StaticString = #filePath, line: UInt = #line) throws
    -> CompactTrigramLM
  {
    if let bundled = CompactTrigramLM.loadBundled(in: Bundle(for: AppState.self)) {
      return bundled
    }
    let repoFile = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Caffee/Resources/caffee-vi-en.cflm")
    XCTAssertTrue(FileManager.default.fileExists(atPath: repoFile.path), file: file, line: line)
    return try CompactTrigramLM(contentsOf: repoFile)
  }

  private func loadBundledEnglishEngine(
    lm: CompactTrigramLM? = nil,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> EnglishTelexAutoFixEngine {
    let resolvedLM = try lm ?? loadBundledLM(file: file, line: line)
    if let bundled = EnglishTelexAutoFixEngine.loadBundled(
      in: Bundle(for: AppState.self), languageModel: resolvedLM)
    {
      return bundled
    }
    let repoFile = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Caffee/Resources/english-top-3000.txt")
    XCTAssertTrue(FileManager.default.fileExists(atPath: repoFile.path), file: file, line: line)
    return try EnglishTelexAutoFixEngine(contentsOf: repoFile, languageModel: resolvedLM)
  }

  /// Simulates full real-time typing through `InputProcessor` and returns the screen text.
  private func simulateTyping(
    _ keystrokes: String,
    method: TypingMethods = .telex,
    appBundleId: String = "com.apple.Notes",
    controller: SmartTypingController,
    config: EngineConfig = EngineConfig(allowForeignConsonants: true),
    clock: @escaping () -> Date = Date.init
  ) -> String {
    let sender = MockReplacementSender()
    let processor = InputProcessor(
      method: method,
      replacementSender: sender,
      selectionDetector: MockSelectionDetector(hasSelection: false),
      config: config
    )
    processor.smartHook = controller
    processor.clock = clock
    processor.changeActiveApp(appBundleId)

    var screen = ""
    for ch in keystrokes {
      let callsBefore = sender.replacementCalls.count
      let res: InputEventResult
      if ch == " " {
        res = processor.handleInputEvent(.keyCode(49))
      } else if ch == "<" {
        res = processor.handleInputEvent(.keyCode(51))
      } else if ch == "\n" {
        res = processor.handleInputEvent(.keyCode(36))
      } else if ch == "\t" {
        res = processor.handleInputEvent(.keyCode(48))
      } else {
        var ev = KeyboardInputEvent.keyCode(0)
        ev.character = ch
        ev.resolvedFromSystem = true
        res = processor.handleInputEvent(ev)
      }

      if sender.replacementCalls.count > callsBefore {
        for call in sender.replacementCalls[callsBefore...] {
          let del = min(call.backspaceCount, screen.count)
          if del > 0 { screen.removeLast(del) }
          screen.append(contentsOf: call.diffChars)
        }
        // When an Enter/Tab replacement passes through, macOS also delivers the keystroke itself.
        if res == .passThrough && (ch == "\n" || ch == "\t") {
          screen.append(ch)
        }
      } else if res == .passThrough {
        if ch == "<" {
          if !screen.isEmpty { screen.removeLast() }
        } else {
          screen.append(ch)
        }
      }
    }
    return screen
  }

  private func makeController(
    mode: SmartLearningMode = .off,
    autoFixEnglishTelex: Bool = true,
    typingMethod: TypingMethods = .telex,
    config: EngineConfig = EngineConfig(allowForeignConsonants: true),
    excludedApps: Set<String> = []
  ) throws -> SmartTypingController {
    let lm = try loadBundledLM()
    let enEngine = try loadBundledEnglishEngine(lm: lm)
    let store = SmartLearningStore(
      databaseURL: tempDir.appendingPathComponent("en-telex-\(UUID().uuidString).sqlite"))
    let controller = SmartTypingController(
      store: store,
      languageModel: lm,
      englishTelexEngine: enEngine
    )
    controller.updateSettings(
      mode: mode,
      excludedApps: excludedApps,
      engineConfig: config,
      autoFixTelexToneOrder: false,
      typingMethod: typingMethod,
      contextGraphMode: .off,
      autoFixEnglishTelex: autoFixEnglishTelex
    )
    return controller
  }

  // MARK: - 1. Resource & Defaults

  func testBundledWordListContainsExactly3000CleanEnglishWords() throws {
    let engine = try loadBundledEnglishEngine()
    XCTAssertEqual(engine.wordCount, 3000)
    for word in engine.englishWords {
      XCTAssertGreaterThanOrEqual(word.count, 2, "Unexpected 1-letter word: \(word)")
      XCTAssertEqual(word, word.lowercased(), "Word must be lowercase: \(word)")
      XCTAssertTrue(
        word.allSatisfy({ $0.isASCII && $0.isLetter }), "Word must be ASCII letters: \(word)")
    }
  }

  @MainActor
  func testSettingDefaultsToOffAndPersistsThroughSmartTypingService() {
    let original = Defaults[.smartAutoFixEnglishTelex]
    defer { Defaults[.smartAutoFixEnglishTelex] = original }

    XCTAssertFalse(Defaults.Keys.smartAutoFixEnglishTelex.defaultValue)

    Defaults[.smartAutoFixEnglishTelex] = false
    let store = SmartLearningStore(
      databaseURL: tempDir.appendingPathComponent("service-default.sqlite"))
    let service = SmartTypingService(store: store)
    XCTAssertFalse(service.autoFixEnglishTelex)
    XCTAssertFalse(service.controller.isEnglishTelexAutoFixEnabled)

    service.autoFixEnglishTelex = true
    XCTAssertTrue(Defaults[.smartAutoFixEnglishTelex])
    XCTAssertTrue(service.controller.isEnglishTelexAutoFixEnabled)

    // Switching to VNI disables Telex-only English auto-fix without losing the saved toggle.
    service.syncTypingMethod(.vni)
    XCTAssertFalse(service.controller.isEnglishTelexAutoFixEnabled)
    service.syncTypingMethod(.telex)
    XCTAssertTrue(service.controller.isEnglishTelexAutoFixEnabled)
  }

  // MARK: - 2. Restores Non-Vietnamese Telex-Mangled English Words

  func testRestoresCommonEnglishWordsMangledByTelexStandaloneWhenSmartModeIsOff() throws {
    let controller = try makeController(mode: .off, autoFixEnglishTelex: true)
    let words = [
      // Double-letter Telex cancel words
      "office", "official", "different", "difficult", "possible", "necessary",
      "password", "coffee", "message", "mission", "session", "issue", "issues",
      "current", "currently", "tomorrow", "reference", "worry", "worried", "sorry",
      "error", "correct", "pass", "less", "miss", "boss", "loss", "losses", "mass",
      "off", "offline", "diff", "buffer", "tests", "costs", "posts", "hosts",
      "marry", "carry", "array", "assign", "assume", "guess", "offer", "effort", "effect",
      // Non-Vietnamese Telex syllables
      "for", "fix", "first", "just", "fast", "far", "her", "here", "per",
      "door", "poor", "soon", "seem", "seems", "gets", "says", "pays", "guys",
      "post", "past", "puts", "war", "wax", "fox", "zero", "zoom", "queue",
      "those", "major", "horse", "sofa", "trees", "rooms", "troops", "pieces", "defense", "of",
    ]

    for word in words {
      let screen = simulateTyping(word + " ", controller: controller)
      XCTAssertEqual(screen, word + " ", "Expected '\(word)' to auto-restore on Space")
    }
  }

  func testPreservesOriginalCasing() throws {
    let controller = try makeController(mode: .off, autoFixEnglishTelex: true)
    XCTAssertEqual(simulateTyping("Office ", controller: controller), "Office ")
    XCTAssertEqual(simulateTyping("DIFFERENT ", controller: controller), "DIFFERENT ")
    XCTAssertEqual(simulateTyping("FOR ", controller: controller), "FOR ")
    XCTAssertEqual(simulateTyping("Password ", controller: controller), "Password ")
    XCTAssertEqual(simulateTyping("Tomorrow ", controller: controller), "Tomorrow ")
  }

  // MARK: - 3. Protects Meaningful Vietnamese Words

  func testNeverRewritesMeaningfulVietnameseSyllables() throws {
    let controller = try makeController(mode: .off, autoFixEnglishTelex: true)

    let vietnamesePairs: [(raw: String, expectedVietnamese: String)] = [
      ("car", "cả"),
      ("sex", "sẽ"),
      ("there", "thể"),
      ("these", "thế"),
      ("theme", "thêm"),
      ("did", "đi"),
      ("been", "bên"),
      ("teen", "tên"),
      ("queen", "quên"),
      ("songs", "sóng"),
      ("its", "ít"),
      ("too", "tô"),
      ("moon", "môn"),
      ("own", "ơn"),
      ("cow", "cơ"),
      ("bow", "bơ"),
      ("low", "lơ"),
      ("now", "nơ"),
      ("how", "hơ"),
      ("last", "lát"),
      ("cast", "cát"),
      ("list", "lít"),
      ("must", "mút"),
      ("lost", "lót"),
      ("most", "mót"),
      ("host", "hót"),
      ("cost", "cót"),
      ("rest", "rét"),
      ("best", "bét"),
      ("test", "tét"),
      ("trust", "trút"),
      ("this", "thí"),
      ("thus", "thú"),
      ("his", "hí"),
      ("has", "há"),
      ("mix", "mĩ"),
      ("six", "sĩ"),
      ("hair", "hải"),
      ("air", "ải"),
      ("sir", "sỉ"),
      ("tree", "trê"),
      ("bee", "bê"),
      ("beer", "bể"),
      ("beef", "bề"),
      ("room", "rôm"),
      ("seen", "sên"),
      ("bar", "bả"),
      ("box", "bõ"),
      ("tax", "tã"),
      ("gas", "gá"),
      ("bus", "bú"),
      ("is", "í"),
      ("as", "á"),
      ("if", "ì"),
      ("us", "ú"),
      ("was", "ứa"),
    ]

    for pair in vietnamesePairs {
      let screen = simulateTyping(pair.raw + " ", controller: controller)
      XCTAssertEqual(
        screen,
        pair.expectedVietnamese + " ",
        "Must preserve meaningful Vietnamese word '\(pair.expectedVietnamese)' when typing '\(pair.raw)'"
      )
    }
  }

  func testFull3000WordInvariantNeverRewritesAnyVietnameseVocabWord() throws {
    let lm = try loadBundledLM()
    let engine = try loadBundledEnglishEngine(lm: lm)
    let configs = [
      EngineConfig(allowForeignConsonants: true, spellingCheck: true),
      EngineConfig(allowForeignConsonants: false, spellingCheck: true),
      EngineConfig(allowForeignConsonants: true, spellingCheck: false),
    ]

    for config in configs {
      for word in engine.englishWords {
        let output = EnglishTelexAutoFixEngine.simulateTelex(word, config: config)
        if let restored = engine.match(
          wordOutput: output,
          rawKeys: word,
          typingMethod: .telex,
          engineConfig: config
        ) {
          XCTAssertEqual(restored, word)
          XCTAssertFalse(
            lm.isVietnamese(CompactTrigramLM.canonicalize(output)),
            "Engine rewrote Vietnamese syllable '\(output)' from '\(word)'"
          )
        }
      }
    }
  }

  // MARK: - 4. Boundaries, Toggle Off, VNI, Spelling Check Off, Undo & Privacy

  func testWorksAcrossSpacePunctuationEnterAndTabBoundaries() throws {
    let controller = try makeController(mode: .off, autoFixEnglishTelex: true)
    XCTAssertEqual(simulateTyping("office.", controller: controller), "office.")
    XCTAssertEqual(simulateTyping("different,", controller: controller), "different,")
    XCTAssertEqual(simulateTyping("(possible)", controller: controller), "(possible)")
    XCTAssertEqual(simulateTyping("pass/fail ", controller: controller), "pass/fail ")
    XCTAssertEqual(simulateTyping("office-hour ", controller: controller), "office-hour ")
    XCTAssertEqual(simulateTyping("password\n", controller: controller), "password\n")
    XCTAssertEqual(simulateTyping("tomorrow\t", controller: controller), "tomorrow\t")
  }

  func testDoesNothingWhenDisabledOrInVNIMode() throws {
    let disabled = try makeController(mode: .off, autoFixEnglishTelex: false)
    XCTAssertEqual(simulateTyping("office ", controller: disabled), "ofice ")
    XCTAssertEqual(simulateTyping("for ", controller: disabled), "fỏ ")

    let vniController = try makeController(
      mode: .off, autoFixEnglishTelex: true, typingMethod: .vni)
    XCTAssertEqual(
      simulateTyping("office ", method: .vni, controller: vniController), "office ")
    XCTAssertNil(
      vniController.matchEnglishTelexAutoFix(
        wordOutput: "fỏ", rawKeys: "for", appBundleId: "com.apple.Notes")
    )
  }

  func testRescuesAdditionalEnglishWordsWhenSpellingCheckIsOff() throws {
    let config = EngineConfig(allowForeignConsonants: true, spellingCheck: false)
    let controller = try makeController(mode: .off, autoFixEnglishTelex: true, config: config)
    for word in ["from", "work", "world", "server", "feature", "browser", "window", "before"] {
      let screen = simulateTyping(word + " ", controller: controller, config: config)
      XCTAssertEqual(
        screen, word + " ", "Expected '\(word)' to restore even with spellingCheck=false")
    }
  }

  func testOneTapUndoRevertsAndSuppressesRepeatRewrite() throws {
    let controller = try makeController(mode: .off, autoFixEnglishTelex: true)
    let fixedTime = Date(timeIntervalSince1970: 1_700_000_000)

    // Typing `for ` restores to `for `; immediate Backspace (`<`) reverts to `fỏ `.
    let undone = simulateTyping("for <", controller: controller, clock: { fixedTime })
    XCTAssertEqual(undone, "fỏ ")

    // After user explicitly undid `fỏ -> for`, the next time respects the suppression.
    let secondTry = simulateTyping("for ", controller: controller, clock: { fixedTime })
    XCTAssertEqual(secondTry, "fỏ ")
  }

  func testRespectsExcludedAppsAndExplicitUserRules() throws {
    let excludedController = try makeController(
      mode: .off,
      autoFixEnglishTelex: true,
      excludedApps: ["com.example.Excluded"]
    )
    XCTAssertEqual(
      simulateTyping(
        "office ", appBundleId: "com.example.Excluded", controller: excludedController),
      "ofice "
    )
    XCTAssertEqual(
      simulateTyping(
        "office ", appBundleId: "com.1password.1password", controller: excludedController),
      "ofice "
    )

    // Priority 1: explicit SmartRule beats the 3,000-word English auto-fix when Smart Glide is on.
    let smartController = try makeController(mode: .smartGlide, autoFixEnglishTelex: true)
    smartController.replaceRules([
      SmartRule(
        id: UUID(),
        triggerOutput: "fỏ",
        triggerRaw: "for",
        replacement: "FOR_CUSTOM",
        category: .manual,
        scope: .allApps,
        requiredPreviousWords: [],
        isEnabled: true,
        createdAt: Date(),
        appliedCount: 0,
        undoCount: 0
      )
    ])
    XCTAssertEqual(simulateTyping("for ", controller: smartController), "FOR_CUSTOM ")
  }
}
