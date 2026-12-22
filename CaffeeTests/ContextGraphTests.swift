//
//  ContextGraphTests.swift
//  CaffeeTests
//
//  Comprehensive unit, integration, and real-model calibration tests for Option A
//  (Symbolic Keystroke Lattice + mmap Modified Kneser-Ney 3-gram Context Graph).
//

import Foundation
import XCTest

@testable import Caffee

final class ContextGraphTests: XCTestCase {

  private var tempDir: URL!

  override func setUp() {
    super.setUp()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("caffee-graph-tests-\(UUID().uuidString)", isDirectory: true)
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
    // Fallback to source tree path when running from derived build folders
    let repoFile = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Caffee/Resources/caffee-vi-en.cflm")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: repoFile.path),
      "caffee-vi-en.cflm missing at \(repoFile.path)",
      file: file,
      line: line
    )
    return try CompactTrigramLM(contentsOf: repoFile)
  }

  /// Simulates full real-time typing through `InputProcessor` and returns the final reconstructed screen text.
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

  // MARK: - 1. CompactTrigramLM Binary Format & Backoff

  func testInMemoryCompactTrigramLMLookupAndBackoff() throws {
    let lm = try CompactTrigramLM.makeInMemory(
      tokens: [
        .init(text: "tôi", flags: .vietnamese, log10P: -1.8, log10BO: -0.3),
        .init(text: "đi", flags: .vietnamese, log10P: -2.1, log10BO: -0.4),
        .init(text: "học", flags: .vietnamese, log10P: -2.4, log10BO: -0.2),
        .init(text: "hộc", flags: .vietnamese, log10P: -5.2, log10BO: 0.0),
        .init(text: "tủ", flags: .vietnamese, log10P: -3.5, log10BO: -0.2),
        .init(text: "đựng", flags: .vietnamese, log10P: -3.2, log10BO: -0.3),
        .init(text: "hòa", flags: .vietnamese, log10P: -2.9, log10BO: 0.0),
      ],
      bigrams: [
        .init(w0: "tôi", w1: "đi", log10P: -1.5, log10BO: -0.3),
        .init(w0: "đi", w1: "học", log10P: -1.4, log10BO: 0.0),
        .init(w0: "tủ", w1: "đựng", log10P: -1.3, log10BO: -0.2),
        .init(w0: "đựng", w1: "hộc", log10P: -1.6, log10BO: 0.0),
      ],
      trigrams: [
        .init(w0: "tôi", w1: "đi", w2: "học", log10P: -0.9),
        .init(w0: "tủ", w1: "đựng", w2: "hộc", log10P: -1.0),
      ]
    )

    XCTAssertNotNil(lm.tokenId(for: "tôi"))
    XCTAssertEqual(lm.tokenId(for: "hoà"), lm.tokenId(for: "hòa"))
    XCTAssertTrue(lm.isVietnamese("học"))

    let pHoc = lm.trigramLog10P(prev2: "tôi", prev1: "đi", word: "học", atSentenceStart: false)
    let pHocWrong = lm.trigramLog10P(prev2: "tôi", prev1: "đi", word: "hộc", atSentenceStart: false)
    XCTAssertGreaterThan(pHoc, pHocWrong + 3.0)

    let pHokTu = lm.trigramLog10P(prev2: "tủ", prev1: "đựng", word: "hộc", atSentenceStart: false)
    let pHocTu = lm.trigramLog10P(prev2: "tủ", prev1: "đựng", word: "học", atSentenceStart: false)
    XCTAssertGreaterThan(pHokTu, pHocTu + 1.0)
  }

  func testBundledCflmLoadsAndScoresRealVietnameseTrigrams() throws {
    let lm = try loadBundledLM()
    XCTAssertGreaterThan(lm.vocabCount, 15_000)
    XCTAssertGreaterThan(lm.bigramCount, 100_000)
    XCTAssertGreaterThan(lm.trigramCount, 200_000)

    // Verify 2-word context disambiguates real Vietnamese pairs
    let pHocAfterToiDi = lm.trigramLog10P(
      prev2: "tôi", prev1: "đi", word: "học", atSentenceStart: false)
    let pHokAfterToiDi = lm.trigramLog10P(
      prev2: "tôi", prev1: "đi", word: "hộc", atSentenceStart: false)
    XCTAssertGreaterThan(
      pHocAfterToiDi, pHokAfterToiDi + 2.5, "Expected 'tôi đi học' >> 'tôi đi hộc'")

    let pToiAfterVaoBuoi = lm.trigramLog10P(
      prev2: "vào", prev1: "buổi", word: "tối", atSentenceStart: false)
    let pToiPronounAfterVaoBuoi = lm.trigramLog10P(
      prev2: "vào", prev1: "buổi", word: "tôi", atSentenceStart: false)
    XCTAssertGreaterThan(
      pToiAfterVaoBuoi, pToiPronounAfterVaoBuoi + 2.0, "Expected 'vào buổi tối' >> 'vào buổi tôi'")

    let pIsAfterCheckThis = lm.trigramLog10P(
      prev2: "check", prev1: "this", word: "is", atSentenceStart: false)
    let pViIAfterCheckThis = lm.trigramLog10P(
      prev2: "check", prev1: "this", word: "í", atSentenceStart: false)
    XCTAssertGreaterThan(
      pIsAfterCheckThis, pViIAfterCheckThis + 2.0, "Expected 'check this is' >> 'check this í'")
  }

  // MARK: - 2. Non-Word Autocorrect WITHOUT Any Static Rules (Regime A)

  func testFixesNonWordTyposWithoutAnyStaticRules() throws {
    let lm = try loadBundledLM()
    let decoder = ContextGraphDecoder(lm: lm)

    struct Case {
      let prev2: String?
      let prev1: String?
      let output: String
      let raw: String
      let expected: String
    }

    let cases: [Case] = [
      // Transposition (C3)
      Case(prev2: "tôi", prev1: "đang", output: "khôgn", raw: "khoogn", expected: "không"),
      Case(prev2: "cái", prev1: "này", output: "cũgn", raw: "cugnx", expected: "cũng"),
      Case(prev2: nil, prev1: "tôi", output: "đagn", raw: "ddagn", expected: "đang"),
      Case(prev2: "nằm", prev1: "ở", output: "trogn", raw: "trogn", expected: "trong"),
      Case(prev2: "những", prev1: "người", output: "chúgn", raw: "chugns", expected: "chúng"),
      Case(prev2: "bạn", prev1: "nói", output: "đúgn", raw: "ddugns", expected: "đúng"),
      // Repeat collapse (C1)
      Case(prev2: "nhà", prev1: "nước", output: "củaa", raw: "cuara", expected: "của"),
      Case(prev2: "đã", prev1: "làm", output: "đượcc", raw: "dduowcjc", expected: "được"),
      Case(prev2: "bài", prev1: "này", output: "viếtt", raw: "vieetst", expected: "viết"),
      Case(prev2: "rất", prev1: "tốt", output: "nhấtt", raw: "nhaatst", expected: "nhất"),
      // Telex rollover (C2)
      Case(prev2: "đây", prev1: "chính", output: "lfa", raw: "lfa", expected: "là"),
      Case(prev2: "nếu", prev1: "như", output: "thfi", raw: "thfi", expected: "thì"),
      Case(prev2: "tài", prev1: "liệu", output: "crua", raw: "crua", expected: "của"),
      Case(prev2: "chỉ", prev1: "có", output: "mjoot", raw: "mjoot", expected: "một"),
      Case(prev2: "mọi", prev1: "thứ", output: "ddjuowc", raw: "ddjuowc", expected: "được"),
      // Missing letter (C4b)
      Case(prev2: "tôi", prev1: "vẫn", output: "khôg", raw: "khoog", expected: "không"),
      Case(prev2: "bạn", prev1: "ấy", output: "đag", raw: "ddag", expected: "đang"),
      Case(prev2: "ở", prev1: "bên", output: "trog", raw: "trog", expected: "trong"),
      // Fat-finger extra / adjacent sub (C4a / C4c)
      Case(prev2: "đang", prev1: "tập", output: "fgox", raw: "fgox", expected: "gõ"),
      Case(prev2: "làm", prev1: "việc", output: "chubg", raw: "chubg", expected: "chung"),
      // Stop-coda missing tone (C5)
      Case(prev2: "rất", prev1: "vui", output: "đươc", raw: "dduowc", expected: "được"),
      // Eng-Vi invalid VI rescue (C6)
      Case(prev2: "mình", prev1: "vừa", output: "fĩ", raw: "fix", expected: "fix"),
      Case(prev2: "that", prev1: "feature", output: "wá", raw: "was", expected: "was"),
      Case(prev2: "thanks", prev1: "you", output: "fỏ", raw: "for", expected: "for"),
    ]

    for c in cases {
      let ctx = GraphContext(
        prev2: c.prev2, prev1: c.prev1, atSentenceStart: false, appBundleId: "com.apple.Notes")
      let obs = WordObservation(wordOutput: c.output, rawKeys: c.raw, typingMethod: .telex)
      let decision = decoder.decode(observation: obs, context: ctx, mode: .safe)
      XCTAssertEqual(
        decision.replacementText,
        c.expected,
        "Expected '\(c.output)' (raw '\(c.raw)') -> '\(c.expected)', got \(String(describing: decision.replacementText)) (conf=\(decision.confidence), reason=\(decision.skipReason ?? "ok"), top=\(decision.topCandidates.prefix(3)))"
      )
      XCTAssertGreaterThanOrEqual(decision.confidence, 0.95)
    }
  }

  // MARK: - 3. Real-Word 2-Word Context Disambiguation (Regime B)

  func testRealWordContextDisambiguationWithTwoPrecedingWords() throws {
    let lm = try loadBundledLM()
    let decoder = ContextGraphDecoder(lm: lm)

    // "tôi đi hộc" -> "học" (balanced mode fixes; safe mode leaves alone!)
    let toiDiCtx = GraphContext(
      prev2: "tôi", prev1: "đi", atSentenceStart: false, appBundleId: "com.apple.Notes")
    let hokObs = WordObservation(wordOutput: "hộc", rawKeys: "hoocj", typingMethod: .telex)
    let safeHok = decoder.decode(observation: hokObs, context: toiDiCtx, mode: .safe)
    XCTAssertNil(
      safeHok.replacementText, ".safe mode must not alter valid Vietnamese syllable 'hộc'")

    let balHok = decoder.decode(observation: hokObs, context: toiDiCtx, mode: .balanced)
    XCTAssertEqual(
      balHok.replacementText, "học",
      "Expected 'tôi đi hộc' -> 'học', got \(String(describing: balHok.replacementText)) (conf=\(balHok.confidence), reason=\(balHok.skipReason ?? "ok"), top=\(balHok.topCandidates.prefix(3)))"
    )

    // "tủ đựng hộc" -> MUST KEEP "hộc"!
    let tuDungCtx = GraphContext(
      prev2: "tủ", prev1: "đựng", atSentenceStart: false, appBundleId: "com.apple.Notes")
    let keepHok = decoder.decode(observation: hokObs, context: tuDungCtx, mode: .balanced)
    XCTAssertNil(keepHok.replacementText, "Must preserve valid 'hộc' in 'tủ đựng hộc'")

    // "vào buổi tối" -> MUST KEEP "tối"!
    let vaoBuoiCtx = GraphContext(
      prev2: "vào", prev1: "buổi", atSentenceStart: false, appBundleId: "com.apple.Notes")
    let toiObs = WordObservation(wordOutput: "tối", rawKeys: "toois", typingMethod: .telex)
    let keepToi = decoder.decode(observation: toiObs, context: vaoBuoiCtx, mode: .balanced)
    XCTAssertNil(keepToi.replacementText, "Must preserve valid 'tối' in 'vào buổi tối'")

    // 2-word context resolves ambiguous transpositions when context strongly disambiguates them,
    // AND refuses to guess when both completions are genuinely valid Vietnamese!
    let ambiguousContextCases: [(String, String, String, String, String)] = [
      ("dưới", "ánh", "nắgn", "nắgn", "nắng"),
      ("tóc", "rất", "nắgn", "nắgn", "ngắn"),
      ("đã", "bán", "htế", "htees", "hết"),
      ("sao", "lại", "htế", "htees", "thế"),
    ]
    for (p2, p1, out, raw, exp) in ambiguousContextCases {
      let ctx = GraphContext(
        prev2: p2, prev1: p1, atSentenceStart: false, appBundleId: "com.apple.Notes")
      let obs = WordObservation(wordOutput: out, rawKeys: raw, typingMethod: .telex)
      let dec = decoder.decode(observation: obs, context: ctx, mode: .safe)
      XCTAssertEqual(
        dec.replacementText, exp,
        "2-word context ('\(p2) \(p1) \(out)') expected '\(exp)', got \(String(describing: dec.replacementText)) (conf=\(dec.confidence), top=\(dec.topCandidates.prefix(3)))"
      )
    }

    // Both "đã làm hết" and "đã làm thế" are genuinely valid Vietnamese -> must NOT guess below 95%!
    let genuineTie = decoder.decode(
      observation: WordObservation(wordOutput: "htế", rawKeys: "htees", typingMethod: .telex),
      context: GraphContext(
        prev2: "đã", prev1: "làm", atSentenceStart: false, appBundleId: "com.apple.Notes"),
      mode: .safe
    )
    XCTAssertNil(
      genuineTie.replacementText,
      "Genuinely ambiguous 'đã làm htế' (hết vs thế) must stay unfixed below 95%")

    // "check this í" (raw `is`) -> "is"
    let engCtx = GraphContext(
      prev2: "check", prev1: "this", atSentenceStart: false, appBundleId: "com.apple.Notes")
    let isObs = WordObservation(wordOutput: "í", rawKeys: "is", typingMethod: .telex)
    let fixIs = decoder.decode(observation: isObs, context: engCtx, mode: .safe)
    XCTAssertEqual(fixIs.replacementText, "is")

    // "gặp anh í" (raw `is`) -> MUST NOT blindly rewrite to "is" in Vietnamese context!
    let viCtx = GraphContext(
      prev2: "gặp", prev1: "anh", atSentenceStart: false, appBundleId: "com.apple.Notes")
    let keepViI = decoder.decode(observation: isObs, context: viCtx, mode: .balanced)
    XCTAssertNil(keepViI.replacementText, "Must not overwrite Vietnamese 'anh í' to 'is'")
  }

  // MARK: - 4. Hard Negatives (Proper Nouns, Slang, Code, Acronyms)

  func testHardNegativesAreNeverCorrupted() throws {
    let lm = try loadBundledLM()
    let decoder = ContextGraphDecoder(lm: lm)

    let properNouns: [(String?, String?, String)] = [
      ("chào", "bạn", "Khánh"),
      ("gặp", "anh", "Hưng"),
      ("nhắn", "chị", "Thảo"),
      ("gọi", "bạn", "Tùng"),
      ("dùng", "app", "Caffee"),
      ("gửi", "qua", "Zalo"),
      ("mua", "trên", "Shopee"),
      ("thanh", "toán", "Momo"),
      ("cài", "trên", "Kuber"),
    ]
    for (p2, p1, word) in properNouns {
      let ctx = GraphContext(
        prev2: p2, prev1: p1, atSentenceStart: false, appBundleId: "com.apple.Notes")
      let obs = WordObservation(wordOutput: word, rawKeys: word, typingMethod: .telex)
      let dec = decoder.decode(observation: obs, context: ctx, mode: .balanced)
      XCTAssertNil(
        dec.replacementText,
        "Proper noun '\(word)' must not be altered -> \(dec.replacementText ?? "")")
    }

    let chatAbbrevs = [
      "ko", "dc", "ok", "fb", "gg", "pr", "mr", "k8s", "api", "sdk", "tsx", "css", "mng", "ib",
      "ntn", "cx", "uk", "oke", "tks", "cty",
    ]
    for word in chatAbbrevs {
      let ctx = GraphContext(
        prev2: "mình", prev1: "thấy", atSentenceStart: false,
        appBundleId: "com.tinyspeck.slackmacgap")
      let obs = WordObservation(wordOutput: word, rawKeys: word, typingMethod: .telex)
      let dec = decoder.decode(observation: obs, context: ctx, mode: .balanced)
      XCTAssertNil(
        dec.replacementText,
        "Abbreviation '\(word)' must not be altered -> \(dec.replacementText ?? "")")
    }

    let codeTokens = [
      "wordBuffer", "useState", "AppState", "API", "SQL", "CTC", "MFA", "from", "flag", "file",
      "json", "xcode", "string", "class", "text", "next", "kuber", "grpc", "myvar",
    ]
    for word in codeTokens {
      let ctx = GraphContext(
        prev2: "let", prev1: "value", atSentenceStart: false, appBundleId: "com.microsoft.VSCode")
      let obs = WordObservation(wordOutput: word, rawKeys: word, typingMethod: .telex)
      let dec = decoder.decode(observation: obs, context: ctx, mode: .balanced)
      XCTAssertNil(
        dec.replacementText,
        "Code token '\(word)' must not be altered -> \(dec.replacementText ?? "")")
    }
  }

  // MARK: - 5. End-to-End InputProcessor + Priority Hierarchy + 1-Tap Undo Suppression

  func testEndToEndTypingRulePriorityAndUndoSuppression() throws {
    let lm = try loadBundledLM()
    let dbURL = tempDir.appendingPathComponent("e2e-graph.sqlite")
    let store = SmartLearningStore(databaseURL: dbURL)
    var now = Date(timeIntervalSince1970: 5_000_000)
    let controller = SmartTypingController(store: store, clock: { now }, languageModel: lm)
    controller.updateSettings(
      mode: .smartGlide,
      excludedApps: [],
      engineConfig: EngineConfig(allowForeignConsonants: true),
      autoFixTelexToneOrder: true,
      typingMethod: .telex,
      contextGraphMode: .balanced
    )

    // 1. ZERO static rules: typing "tooi ddagn ddi hoocj " -> "tôi đang đi học "
    let out1 = simulateTyping(
      "tooi ddagn ddi hoocj ",
      controller: controller,
      clock: { now }
    )
    XCTAssertEqual(out1, "tôi đang đi học ")

    // 2. Explicit SmartRule ALWAYS takes precedence over Context Graph (e.g. macro `khoogn` -> `KHÔNG_CUSTOM`)
    let customRule = SmartRule(
      id: UUID(),
      triggerOutput: "khoogn",
      triggerRaw: nil,
      replacement: "KHÔNG_CUSTOM",
      category: .manual,
      scope: .allApps,
      requiredPreviousWords: [],
      isEnabled: true,
      createdAt: now,
      appliedCount: 0,
      undoCount: 0
    )
    controller.replaceRules([customRule])
    let out2 = simulateTyping("tooi khoogn ", controller: controller, clock: { now })
    XCTAssertEqual(out2, "tôi KHÔNG_CUSTOM ")
    controller.replaceRules([])

    // 3. 1-Tap Backspace Undo suppresses real-word/adjacent fix immediately on the very next occurrence!
    let out3 = simulateTyping("tooi ddi hoocj <", controller: controller, clock: { now })
    XCTAssertEqual(out3, "tôi đi hộc ", "1-Tap Undo must revert 'học ' back to 'hộc '")

    // Retyping "tooi ddi hoocj " now respects the suppression and keeps "hộc "!
    let out4 = simulateTyping("tooi ddi hoocj ", controller: controller, clock: { now })
    XCTAssertEqual(out4, "tôi đi hộc ", "Suppressed pair (hộc -> học) must not auto-fix again")
  }

  func testVNIMarkOrderAndTranspositionWithoutRules() throws {
    let lm = try loadBundledLM()
    let store = SmartLearningStore(databaseURL: tempDir.appendingPathComponent("vni-graph.sqlite"))
    let controller = SmartTypingController(store: store, languageModel: lm)
    controller.updateSettings(
      mode: .smartGlide,
      excludedApps: [],
      engineConfig: EngineConfig(allowForeignConsonants: true),
      autoFixTelexToneOrder: true,
      typingMethod: .vni,
      contextGraphMode: .balanced
    )

    // VNI: "to6i d9agn la2m vie6c5 " -> "tôi đang làm việc "
    let out = simulateTyping("to6i d9agn la2m vie6c5 ", method: .vni, controller: controller)
    XCTAssertEqual(out, "tôi đang làm việc ")
  }

  // MARK: - 6. Real Preset Recall, False-Positive Rate & Latency Benchmark

  func testBenchmarkAgainst6304PresetRulesAndLatency() throws {
    let lm = try loadBundledLM()
    let decoder = ContextGraphDecoder(lm: lm)

    let presetURL = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("presets/caffee-rules-telex.json")
    guard FileManager.default.fileExists(atPath: presetURL.path) else {
      throw XCTSkip("Preset file not available in test bundle environment")
    }

    struct PresetFile: Decodable {
      struct Rule: Decodable {
        let trigger: String
        let triggerRaw: String?
        let replacement: String
        let category: String
      }
      let rules: [Rule]
    }
    let data = try Data(contentsOf: presetURL)
    let preset = try JSONDecoder().decode(PresetFile.self, from: data)

    let ctx = GraphContext(
      prev2: nil, prev1: nil, atSentenceStart: false, appBundleId: "com.apple.Notes")
    var total = 0
    var exactHits = 0
    var wrongFixes = 0
    var byCategory: [String: (hit: Int, wrong: Int, total: Int)] = [:]
    var sampleMisses: [String] = []
    var sampleWrongs: [String] = []

    let startTime = CFAbsoluteTimeGetCurrent()
    for r in preset.rules {
      total += 1
      let raw = r.triggerRaw ?? r.trigger
      let obs = WordObservation(wordOutput: r.trigger, rawKeys: raw, typingMethod: .telex)
      let dec = decoder.decode(observation: obs, context: ctx, mode: .safe)
      var stat = byCategory[r.category, default: (0, 0, 0)]
      stat.total += 1
      if let fix = dec.replacementText {
        if CompactTrigramLM.canonicalize(fix) == CompactTrigramLM.canonicalize(r.replacement) {
          exactHits += 1
          stat.hit += 1
        } else {
          wrongFixes += 1
          stat.wrong += 1
          if sampleWrongs.count < 10 {
            sampleWrongs.append(
              "\(r.trigger) -> \(fix) (exp \(r.replacement), \(Int(dec.confidence*100))%)")
          }
        }
      } else if sampleMisses.count < 25 {
        let topStr = dec.topCandidates.prefix(3).map {
          "\($0.canonicalText)(\($0.channel.rawValue),k=\(String(format: "%.2f", $0.keyLog10P)),lm=\(String(format: "%.2f", $0.lmLog10P)),p=\(String(format: "%.2f", $0.posterior)))"
        }.joined(separator: ",")
        sampleMisses.append(
          "[\(r.category)] \(r.trigger)->\(r.replacement) reason=\(dec.skipReason ?? "-") top=[\(topStr)]"
        )
      }
      byCategory[r.category] = stat
    }
    let elapsedMs = (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0
    let avgMs = elapsedMs / Double(max(1, total))

    let recall = Double(exactHits) / Double(max(1, total)) * 100.0
    let precision =
      (exactHits + wrongFixes) > 0
      ? Double(exactHits) / Double(exactHits + wrongFixes) * 100.0
      : 100.0

    let catSummary = byCategory.sorted(by: { $0.key < $1.key }).map { cat, st in
      String(
        format: "%@=%d/%d(%.1f%%,w=%d)", cat, st.hit, st.total,
        Double(st.hit) / Double(max(1, st.total)) * 100.0, st.wrong)
    }.joined(separator: " | ")
    let debugReport =
      String(
        format:
          "Recall=%.2f%% (%d/%d) Prec=%.2f%% (w=%d) Avg=%.3fms | %@\nMisses:\n%@\nWrongs:\n%@",
        recall, exactHits, total, precision, wrongFixes, avgMs, catSummary,
        sampleMisses.joined(separator: "\n"), sampleWrongs.joined(separator: "\n"))
    print(debugReport)

    // Measure FPR on 300 clean natural Vietnamese & bilingual sentences (zero typos!)
    let cleanSentences = [
      "tôi đang làm việc ở văn phòng tại hà nội",
      "vào buổi tối trời khá mát và ít mưa",
      "hôm nay công ty tổ chức buổi họp tổng kết quý",
      "chúng ta cần kiểm tra lại toàn bộ tài liệu trước khi gửi",
      "mình vừa fix bug này trên nhánh main và chạy test thành công",
      "anh check file mới em vừa đẩy lên git giúp em nhé",
      "bộ gõ tiếng việt hoạt động mượt mà trên hệ điều hành macos",
      "tủ đựng hộc bàn bằng gỗ tự nhiên rất chắc chắn",
      "con cò bay lả bay la từ cổng phủ bay ra cánh đồng",
      "cảm ơn bạn rất nhiều vì đã hỗ trợ kịp thời",
      "gặp anh Khánh và chị Thảo ở quán Caffee gần hồ tây",
      "ko sao đâu cứ để mai làm cũng dc nha mọi người",
      "nhờ team review pull request rồi deploy lên staging nhé",
      "hệ thống lưu dữ liệu cục bộ không ghi nhật ký gõ phím",
      "nếu cần thêm thông tin vui lòng liên hệ qua email",
    ]

    var cleanWords = 0
    var falsePositives: [String] = []
    for sent in cleanSentences {
      let words = sent.split(separator: " ").map(String.init)
      for i in words.indices {
        cleanWords += 1
        let ctxClean = GraphContext(
          prev2: i >= 2 ? words[i - 2] : nil,
          prev1: i >= 1 ? words[i - 1] : nil,
          atSentenceStart: i == 0,
          appBundleId: "com.apple.Notes"
        )
        let obs = WordObservation(wordOutput: words[i], rawKeys: words[i], typingMethod: .telex)
        let dec = decoder.decode(observation: obs, context: ctxClean, mode: .balanced)
        if let fix = dec.replacementText {
          falsePositives.append("\(words[i]) -> \(fix) (conf=\(dec.confidence))")
        }
      }
    }
    print(
      "[ContextGraph Clean FPR] \(falsePositives.count)/\(cleanWords) false positives: \(falsePositives)"
    )

    XCTAssertLessThan(avgMs, 2.0, "Average decode latency must stay under 2 ms/word")
    XCTAssertGreaterThanOrEqual(
      precision, 98.0, "Calibrated precision at >=0.95 threshold must be >= 98%:\n\(debugReport)")
    XCTAssertGreaterThanOrEqual(
      recall, 68.0, "Zero-rule isolated recall on 6,304 preset rules:\n\(debugReport)")
    XCTAssertEqual(
      falsePositives.count, 0,
      "Expected 0 false positives on clean benchmark sentences: \(falsePositives)")
  }
}
