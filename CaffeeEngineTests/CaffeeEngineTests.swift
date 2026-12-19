//
//  CaffeeEngineTests.swift
//  CaffeeEngineTests
//
//  Standalone tests for the zero-dependency CaffeeEngine Swift Package:
//  - Core Telex/VNI unit tests (cancel, z/0, standalone w, oo rime, edge syllables)
//  - Full ~9k Vietnamese syllable round-trip corpus + final-syllable validation
//  - Deterministic seeded fuzz / property-based tests (2,500+ sequences)
//  - Corpus throughput benchmark
//

import CaffeeEngine
import Foundation
import XCTest

final class CaffeeEngineTests: XCTestCase {

  // MARK: - Minimal Engine Driver

  private struct Driver {
    let engine: any TypingMethod
    let config: EngineConfig
    var state: TiengVietState
    var keys: [Character] = []
    var transformed = ""
    var stopProcessing = false

    init(method: TypingMethods, config: EngineConfig = EngineConfig()) {
      self.engine = method == .telex ? Telex() : VNI()
      self.config = config
      self.state = .empty(config: config)
    }

    mutating func push(_ char: Character) {
      keys.append(char)
      if stopProcessing {
        transformed.append(char)
        return
      }
      switch engine.push(char: char, state: state) {
      case .insertRaw(let next), .applyMark(let next):
        state = next
        transformed = next.transformed
      case .toggleToRaw(let next):
        state = next
        stopProcessing = true
        transformed = next.transformed
      case .recover(let next):
        state = next
        stopProcessing = true
        transformed = String(keys)
      }
    }

    mutating func type(_ text: String) -> String {
      for ch in text { push(ch) }
      return transformed
    }
  }

  private func type(
    _ text: String,
    method: TypingMethods = .telex,
    config: EngineConfig = EngineConfig()
  ) -> String {
    var driver = Driver(method: method, config: config)
    return driver.type(text)
  }

  // MARK: - Core Unit Tests

  func testFlatASCIITrieCaseInsensitiveMatching() {
    let onsetTrie = TiengViet.phuAmDauTrie(allowForeign: false)
    XCTAssertEqual(onsetTrie.findLongestPrefix(in: "ngh"), "ngh")
    XCTAssertEqual(onsetTrie.findLongestPrefix(in: "nGhIem"), "nGh")
    XCTAssertEqual(onsetTrie.findLongestPrefix(in: "TRUONG"), "TR")
    XCTAssertNil(onsetTrie.findLongestPrefix(in: "zalo"))
    XCTAssertNil(onsetTrie.findLongestPrefix(in: "123"))

    let foreignTrie = TiengViet.phuAmDauTrie(allowForeign: true)
    XCTAssertEqual(foreignTrie.findLongestPrefix(in: "Zalo"), "Z")
    XCTAssertEqual(foreignTrie.findLongestPrefix(in: "wifi"), "w")

    let match = onsetTrie.matchLongestPrefix(in: Array("nGhIeM"), from: 0)
    XCTAssertEqual(match?.length, 3)
    XCTAssertEqual(match.flatMap { Onset(rawValue: UInt8($0.id)) }, .ngh)

    // Compact node count (no caseVariants explosion!)
    XCTAssertLessThan(onsetTrie.nodeCount, 40)
    XCTAssertLessThan(TiengViet.NguyenAmTrie.nodeCount, 50)
    XCTAssertLessThan(TiengViet.PhuAmCuoiTrie.nodeCount, 15)
  }

  func testTelexCoreAndStateDrivenCancel() {
    XCTAssertEqual(type("tieengs"), "tiếng")
    XCTAssertEqual(type("dduwowcj"), "được")
    XCTAssertEqual(type("NGHIEEMJ"), "NGHIỆM")
    XCTAssertEqual(type("TrUOWNGf"), "TrƯỜNG")

    // Adjacent & non-adjacent double-tap cancel
    XCTAssertEqual(type("mass"), "mas")
    XCTAssertEqual(type("hoofnf"), "hônf")
    XCTAssertEqual(type("tieenss"), "tiêns")
    XCTAssertEqual(type("ddi"), "đi")
    XCTAssertEqual(type("dddi"), "ddi")
    XCTAssertEqual(type("daud"), "đau")
    XCTAssertEqual(type("daudd"), "daud")
  }

  func testVNICoreAndStateDrivenCancel() {
    XCTAssertEqual(type("tie6ng1", method: .vni), "tiếng")
    XCTAssertEqual(type("d9u7o7c5", method: .vni), "được")
    XCTAssertEqual(type("ma11", method: .vni), "ma1")
    XCTAssertEqual(type("tie6n11", method: .vni), "tiên1")
    XCTAssertEqual(type("d99i", method: .vni), "d9i")
  }

  func testToneRemovalZAndZero() {
    // Telex z
    XCTAssertEqual(type("hoofz"), "hô")
    XCTAssertEqual(type("hoofzz"), "hôz")
    XCTAssertEqual(type("masz"), "ma")
    XCTAssertEqual(type("maszz"), "maz")

    // VNI 0
    XCTAssertEqual(type("ho620", method: .vni), "hô")
    XCTAssertEqual(type("ho6200", method: .vni), "hô0")
    XCTAssertEqual(type("ma10", method: .vni), "ma")
    XCTAssertEqual(type("ma100", method: .vni), "ma0")
  }

  func testStandaloneWAndDoubleCancel() {
    XCTAssertEqual(type("w"), "ư")
    XCTAssertEqual(type("W"), "Ư")
    XCTAssertEqual(type("ww"), "w")
    XCTAssertEqual(type("WW"), "W")
    XCTAssertEqual(type("tw"), "tư")
    XCTAssertEqual(type("twf"), "từ")
    XCTAssertEqual(type("tww"), "tw")
    XCTAssertEqual(type("ngw"), "ngư")
    XCTAssertEqual(type("ddw"), "đư")

    let disabled = EngineConfig(telexStandaloneW: false)
    XCTAssertEqual(type("w", config: disabled), "w")
    XCTAssertEqual(type("tw", config: disabled), "tw")
  }

  func testDoubleORimeAndEdgeSyllables() {
    let cases: [(keys: String, expected: String)] = [
      ("booong", "boong"),
      ("xooong", "xoong"),
      ("sooocs", "soóc"),
      ("booongs", "boóng"),
      ("xooongf", "xoòng"),
      ("mooocs", "moóc"),
      ("quyuj", "quỵu"),
      ("yeengr", "yểng"),
      ("loengr", "loẻng"),
      ("xoengr", "xoẻng"),
      ("giemf", "gièm"),
      ("giepj", "giẹp"),
      ("gieengs", "giếng"),
      ("giangs", "giáng"),
      ("thuowr", "thuở"),
      ("huow", "huơ"),
      ("ngoeof", "ngoèo"),
      ("ngoaof", "ngoào"),
    ]
    for item in cases {
      var driver = Driver(method: .telex)
      let out = driver.type(item.keys)
      XCTAssertEqual(out, item.expected, item.keys)
      XCTAssertFalse(driver.stopProcessing, item.keys)
      XCTAssertTrue(
        TiengVietValidator.isValidFinalSyllable(driver.state),
        "\(item.expected) (\(item.keys)) must pass final-syllable validation"
      )
    }
  }

  func testTonePlacementOptions() {
    let first = EngineConfig(tonePlacement: .firstVowel)
    let second = EngineConfig(tonePlacement: .secondVowel)
    XCTAssertEqual(type("hoaf", config: first), "hòa")
    XCTAssertEqual(type("hoaf", config: second), "hoà")
    XCTAssertEqual(type("thuyr", config: first), "thủy")
    XCTAssertEqual(type("thuyr", config: second), "thuỷ")
    XCTAssertEqual(type("khoer", config: first), "khỏe")
    XCTAssertEqual(type("khoer", config: second), "khoẻ")
  }

  func testFinalSyllableValidationRejectsInvalidForms() {
    let invalidInputs = [
      "user", "more", "root", "core", "true", "blue", "code", "node", "view", "type", "byte",
    ]
    for word in invalidInputs {
      var driver = Driver(method: .telex)
      _ = driver.type(word)
      if !driver.stopProcessing {
        XCTAssertFalse(
          TiengVietValidator.isValidFinalSyllable(driver.state),
          "English word '\(word)' (output '\(driver.transformed)') should fail final validation"
        )
      }
    }
  }

  func testMarkedNucleusMatchesTransformerExhaustively() {
    // Verify MarkedNucleus.resolve agrees 100% with TiengVietTransformer.apDungDauMu
    // for every (Nucleus, DauMu, mocCaHai, hasCoda) combination.
    let validMarkedStrings: Set<String> = [
      "ă", "â", "ê", "ô", "ơ", "ư",
      "âu", "ây", "êu", "ôi", "ơi", "ưa", "ưi", "ưu",
      "iê", "yê", "uô", "ươ", "uơ", "oă", "uâ", "uê",
      "iêu", "yêu", "uôi", "ươi", "ươu", "uây", "uyê",
    ]

    for nucleus in Nucleus.allCases where nucleus != .none {
      for dauMu in [DauMu.khongMu, .muUp, .muMoc, .muNgua] {
        for mocCaHai in [false, true] {
          for hasCoda in [false, true] {
            var tp = ThanhPhanTieng()
            tp.nucleus = nucleus
            tp.nguyenAm = Array(nucleus.pattern)
            tp.chuaNguyenAmUO = nucleus.containsUO
            if hasCoda {
              tp.coda = .n
              tp.phuAmCuoi = ["n"]
            }
            var transformed = tp
            TiengVietTransformer.apDungDauMu(
              vaoTieng: &transformed, dauMu: dauMu, mocCaHai: mocCaHai)
            let markedStr = String(transformed.nguyenAm)
            let resolved = MarkedNucleus.resolve(
              nucleus: nucleus, dauMu: dauMu, mocCaHai: mocCaHai, hasCoda: hasCoda)

            if markedStr == nucleus.pattern {
              XCTAssertEqual(
                resolved, .bare(nucleus),
                "Expected bare for \(nucleus.pattern) + \(dauMu) moc=\(mocCaHai) coda=\(hasCoda)")
            } else if validMarkedStrings.contains(markedStr) {
              XCTAssertNotEqual(
                resolved, .invalid,
                "Expected valid marked for \(markedStr) from \(nucleus.pattern) + \(dauMu)")
              XCTAssertNotEqual(
                resolved, .bare(nucleus),
                "Expected non-bare for \(markedStr) from \(nucleus.pattern) + \(dauMu)")
            } else {
              XCTAssertEqual(
                resolved, .invalid,
                "Expected invalid for \(markedStr) from \(nucleus.pattern) + \(dauMu)")
            }
          }
        }
      }
    }
  }

  // MARK: - Full ~9k Syllable Corpus

  private struct ToneSpec {
    let combining: String
    let telex: Character
    let vni: Character
    let allowedAfterStop: Bool
  }

  private static let tones: [ToneSpec] = [
    ToneSpec(combining: "", telex: " ", vni: " ", allowedAfterStop: false),
    ToneSpec(combining: "\u{0301}", telex: "s", vni: "1", allowedAfterStop: true),
    ToneSpec(combining: "\u{0300}", telex: "f", vni: "2", allowedAfterStop: false),
    ToneSpec(combining: "\u{0309}", telex: "r", vni: "3", allowedAfterStop: false),
    ToneSpec(combining: "\u{0303}", telex: "x", vni: "4", allowedAfterStop: false),
    ToneSpec(combining: "\u{0323}", telex: "j", vni: "5", allowedAfterStop: true),
  ]

  private static let stopCodas: Set<String> = ["c", "ch", "p", "t"]
  private static let allCodas = ["c", "ch", "m", "n", "ng", "nh", "p", "t"]

  private static let plainNuclei: [(nucleus: String, codas: [String])] = [
    ("a", [""] + allCodas),
    ("ă", ["c", "m", "n", "ng", "p", "t"]),
    ("â", ["c", "m", "n", "ng", "p", "t"]),
    ("e", ["", "c", "m", "n", "ng", "p", "t"]),
    ("ê", ["", "ch", "m", "n", "nh", "p", "t"]),
    ("i", ["", "ch", "m", "n", "nh", "p", "t"]),
    ("o", ["", "c", "m", "n", "ng", "p", "t"]),
    ("ô", ["", "c", "m", "n", "ng", "p", "t"]),
    ("ơ", ["", "m", "n", "p", "t"]),
    ("u", ["", "c", "m", "n", "ng", "p", "t"]),
    ("ư", ["", "c", "m", "n", "ng", "t"]),
    ("ai", [""]), ("ao", [""]), ("au", [""]), ("ay", [""]), ("âu", [""]), ("ây", [""]),
    ("eo", [""]), ("êu", [""]), ("ia", [""]), ("iu", [""]), ("oi", [""]), ("ôi", [""]),
    ("ơi", [""]), ("ua", [""]), ("ui", [""]), ("ưa", [""]), ("ưi", [""]), ("ưu", [""]),
    ("iê", ["c", "m", "n", "ng", "p", "t"]),
    ("iêu", [""]),
    ("uô", ["c", "m", "n", "ng", "t"]),
    ("uôi", [""]),
    ("ươ", ["c", "m", "n", "ng", "p", "t"]),
    ("ươi", [""]), ("ươu", [""]),
  ]

  private static let glideNuclei: [(nucleus: String, codas: [String])] = [
    ("oa", [""] + allCodas),
    ("oă", ["c", "n", "ng", "t"]),
    ("oe", ["", "n", "t"]),
    ("oeo", [""]),
    ("oai", [""]), ("oao", [""]), ("oay", [""]), ("uây", [""]),
    ("uâ", ["n", "ng", "t"]),
    ("uê", ["nh", "ch"]),
    ("uy", ["", "nh", "ch", "p", "t"]),
    ("uyê", ["n", "t"]),
  ]
  private static let glideOnsets = ["", "h", "kh", "l", "ng", "nh", "th", "t", "x", "ch", "đ", "d"]

  private static let quNuclei: [(nucleus: String, codas: [String])] = [
    ("a", [""] + allCodas), ("ă", ["c", "n", "ng", "t"]), ("â", ["n", "ng", "t"]),
    ("e", ["", "n", "t"]), ("ê", ["", "nh", "ch"]), ("ơ", [""]), ("y", ["", "nh", "t"]),
    ("yê", ["n", "t"]), ("ai", [""]), ("ay", [""]), ("ao", [""]),
  ]

  private static let giNuclei: [(nucleus: String, codas: [String])] = [
    ("a", [""] + allCodas), ("ă", ["c", "m", "n", "ng", "p", "t"]),
    ("â", ["c", "m", "n", "ng", "p", "t"]), ("e", [""]), ("o", [""]), ("ô", ["", "ng"]),
    ("ơ", [""]), ("u", ["", "c", "m", "n", "p"]), ("ư", [""]), ("ai", [""]), ("au", [""]),
    ("ay", [""]),
  ]

  private static let onsets = [
    "", "b", "c", "ch", "d", "đ", "g", "gh", "gi", "h", "k", "kh", "l", "m", "n", "ng", "ngh",
    "nh", "ph", "qu", "r", "s", "t", "th", "tr", "v", "x",
  ]

  private static func nuclei(for onset: String) -> [(nucleus: String, codas: [String])] {
    let backVowels: Set<Character> = ["a", "ă", "â", "o", "ô", "ơ", "u", "ư"]
    let frontOnly: Set<Character> = ["e", "ê", "i"]
    func startsWith(_ set: Set<Character>, _ nucleus: String) -> Bool {
      nucleus.first.map(set.contains) ?? false
    }
    switch onset {
    case "c":
      return plainNuclei.filter { startsWith(backVowels, $0.nucleus) }
    case "k":
      return plainNuclei.filter { startsWith(frontOnly, $0.nucleus) || $0.nucleus == "iê" }
    case "g", "ng":
      return plainNuclei.filter {
        startsWith(backVowels, $0.nucleus) && !["ua", "uô", "uôi"].contains($0.nucleus)
      }
    case "gh", "ngh":
      return plainNuclei.filter {
        startsWith(frontOnly, $0.nucleus) || $0.nucleus == "iê"
      }.filter { $0.nucleus != "ia" && $0.nucleus != "iu" }
    case "qu": return quNuclei
    case "gi": return giNuclei
    default: return plainNuclei
    }
  }

  private static func toneIndex(of nucleus: [Character], hasCoda: Bool) -> Int {
    let marked = nucleus.indices.filter { "ăâêôơư".contains(nucleus[$0]) }
    if let last = marked.last { return last }
    switch nucleus.count {
    case 1: return 0
    case 2: return hasCoda ? 1 : 0
    default: return 1
    }
  }

  private struct Syllable {
    let onset: String
    let nucleus: String
    let coda: String
    let tone: Int
    let written: String
  }

  private static let corpus: [Syllable] = {
    var result: [Syllable] = []
    func add(onset: String, nucleus: String, codas: [String]) {
      for coda in codas {
        for tone in tones.indices {
          if stopCodas.contains(coda) && !tones[tone].allowedAfterStop { continue }
          var letters = Array(nucleus)
          let idx = toneIndex(of: letters, hasCoda: !coda.isEmpty)
          letters[idx] = Character(
            (String(letters[idx]) + tones[tone].combining).precomposedStringWithCanonicalMapping)
          let written = (onset + String(letters) + coda).precomposedStringWithCanonicalMapping
          result.append(
            Syllable(onset: onset, nucleus: nucleus, coda: coda, tone: tone, written: written))
        }
      }
    }
    for onset in onsets {
      for (nucleus, codas) in nuclei(for: onset) {
        add(onset: onset, nucleus: nucleus, codas: codas)
      }
    }
    for onset in glideOnsets {
      for (nucleus, codas) in glideNuclei {
        if onset == "d" && nucleus == "oe" { continue }
        add(onset: onset, nucleus: nucleus, codas: codas)
      }
    }
    return result
  }()

  private static func encodeKeys(
    _ text: String,
    method: TypingMethods,
    hornEachVowel: Bool
  ) -> String {
    var output = ""
    let letters = Array(text)
    var i = 0
    while i < letters.count {
      let c = letters[i]
      if c == "ư", i + 1 < letters.count, letters[i + 1] == "ơ", !hornEachVowel {
        output.append(method == .telex ? "uow" : "uo7")
        i += 2
        continue
      }
      if method == .telex {
        switch c {
        case "â": output.append("aa")
        case "ê": output.append("ee")
        case "ô": output.append("oo")
        case "ă": output.append("aw")
        case "ơ": output.append("ow")
        case "ư": output.append("uw")
        case "đ": output.append("dd")
        default: output.append(c)
        }
      } else {
        switch c {
        case "â": output.append("a6")
        case "ê": output.append("e6")
        case "ô": output.append("o6")
        case "ă": output.append("a8")
        case "ơ": output.append("o7")
        case "ư": output.append("u7")
        case "đ": output.append("d9")
        default: output.append(c)
        }
      }
      i += 1
    }
    return output
  }

  private static func keystrokes(
    for syllable: Syllable,
    method: TypingMethods,
    toneAfterNucleus: Bool,
    hornEachVowel: Bool
  ) -> String {
    let tone = tones[syllable.tone]
    let toneKey = syllable.tone == 0 ? "" : String(method == .telex ? tone.telex : tone.vni)
    let onset = encodeKeys(syllable.onset, method: method, hornEachVowel: hornEachVowel)
    let nucleus = encodeKeys(syllable.nucleus, method: method, hornEachVowel: hornEachVowel)
    let coda = syllable.coda
    return toneAfterNucleus
      ? onset + nucleus + toneKey + coda
      : onset + nucleus + coda + toneKey
  }

  func testFullCorpusRoundTripAndFinalValidation() {
    XCTAssertGreaterThan(Self.corpus.count, 8_000)

    var failures: [String] = []
    for method in [TypingMethods.telex, .vni] {
      for toneAfterNucleus in [false, true] {
        for syllable in Self.corpus {
          if toneAfterNucleus && syllable.coda.isEmpty { continue }
          let keys = Self.keystrokes(
            for: syllable, method: method, toneAfterNucleus: toneAfterNucleus, hornEachVowel: false)
          var driver = Driver(method: method)
          let actual = driver.type(keys)
          if actual != syllable.written {
            failures.append(
              "[\(method.rawValue)/after=\(toneAfterNucleus)] \(keys) → \(actual) (expected \(syllable.written))"
            )
          }
          if method == .telex && !toneAfterNucleus {
            if !TiengVietValidator.isValidFinalSyllable(driver.state) {
              failures.append("final-validation rejected \(syllable.written) (\(keys))")
            }
          }
        }
      }

      // Horn each vowel (`uwow` / `u7o7`)
      for syllable in Self.corpus where syllable.written.contains("ươ") {
        let keys = Self.keystrokes(
          for: syllable, method: method, toneAfterNucleus: false, hornEachVowel: true)
        let actual = type(keys, method: method)
        if actual != syllable.written {
          failures.append(
            "[\(method.rawValue)/hornEach] \(keys) → \(actual) (expected \(syllable.written))")
        }
      }
    }

    XCTAssertTrue(
      failures.isEmpty,
      "Corpus failures (\(failures.count)):\n" + failures.prefix(30).joined(separator: "\n")
    )
  }

  // MARK: - Deterministic Seeded Fuzz / Property-Based Tests

  private struct SplitMix64 {
    var state: UInt64

    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }

    mutating func nextInt(upperBound: Int) -> Int {
      Int(next() % UInt64(upperBound))
    }
  }

  func testDeterministicFuzzStateInvariants() {
    var rng = SplitMix64(state: 0xCAFE_BEEF_2026_0003)
    let alphabet: [Character] = Array(
      "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789<<<<<<")
    let configs = [
      EngineConfig(allowForeignConsonants: false, tonePlacement: .firstVowel, spellingCheck: true),
      EngineConfig(allowForeignConsonants: true, tonePlacement: .secondVowel, spellingCheck: true),
      EngineConfig(allowForeignConsonants: false, tonePlacement: .firstVowel, spellingCheck: false),
    ]
    let engines: [any TypingMethod] = [Telex(), VNI()]

    let sequenceCount = 2_500
    for seq in 0..<sequenceCount {
      let engine = engines[seq % engines.count]
      let config = configs[seq % configs.count]
      var state = TiengVietState.empty(config: config)
      let length = 4 + rng.nextInt(upperBound: 20)

      for _ in 0..<length {
        let ch = alphabet[rng.nextInt(upperBound: alphabet.count)]
        if ch == "<" {
          let prevLen = state.chuKhongDau.count
          state = engine.pop(state: state)
          if prevLen == 0 {
            XCTAssertTrue(state.isBlank)
          } else {
            XCTAssertEqual(state.chuKhongDau.count, prevLen - 1)
          }
        } else {
          switch engine.push(char: ch, state: state) {
          case .insertRaw(let next), .applyMark(let next),
            .toggleToRaw(let next), .recover(let next):
            state = next
          }
        }

        // State invariants that must ALWAYS hold after every push/pop:
        if state.isBlank {
          XCTAssertEqual(state.dauThanh, .bang)
          XCTAssertEqual(state.dauMu, .khongMu)
          XCTAssertFalse(state.gachD)
          XCTAssertFalse(state.mocCaHai)
          XCTAssertFalse(state.hornAfterO)
          XCTAssertFalse(state.circumflexOLocked)
          XCTAssertEqual(state.transformed, "")
        }
        if state.thanhPhanTieng.nucleus == .none {
          XCTAssertTrue(state.thanhPhanTieng.nguyenAm.isEmpty)
        } else {
          XCTAssertFalse(state.thanhPhanTieng.nguyenAm.isEmpty)
        }
        if state.thanhPhanTieng.onset == .none {
          XCTAssertTrue(state.thanhPhanTieng.phuAmDau.isEmpty)
        }
        if state.thanhPhanTieng.coda == .none {
          XCTAssertTrue(state.thanhPhanTieng.phuAmCuoi.isEmpty)
        }
        if state.dauMu != .muMoc {
          XCTAssertFalse(state.mocCaHai)
          XCTAssertFalse(state.hornAfterO)
        }

        // Invariant: needsRecovery == true MUST imply !isValidFinalSyllable(state)
        if config.spellingCheck && state.needsRecovery {
          XCTAssertFalse(
            TiengVietValidator.isValidFinalSyllable(state),
            "needsRecovery state must never pass isValidFinalSyllable: \(String(state.chuKhongDau))"
          )
        }

        // Transform must never crash
        _ = state.transformed
      }

      // Popping all remaining characters must return cleanly to blank state
      while !state.isBlank {
        state = engine.pop(state: state)
      }
      XCTAssertEqual(state.dauThanh, .bang)
      XCTAssertEqual(state.dauMu, .khongMu)
      XCTAssertFalse(state.gachD)
    }
  }

  // MARK: - Performance Benchmark

  func testCorpusThroughputPerformance() {
    let preencoded: [(keys: [Character], expected: String)] = Self.corpus.map { syllable in
      let keys = Self.keystrokes(
        for: syllable, method: .telex, toneAfterNucleus: false, hornEachVowel: false)
      return (Array(keys), syllable.written)
    }
    let telex = Telex()
    let config = EngineConfig()

    let start = CFAbsoluteTimeGetCurrent()
    var matched = 0
    for item in preencoded {
      var state = TiengVietState.empty(config: config)
      for ch in item.keys {
        switch telex.push(char: ch, state: state) {
        case .insertRaw(let next), .applyMark(let next),
          .toggleToRaw(let next), .recover(let next):
          state = next
        }
      }
      if state.transformed == item.expected && TiengVietValidator.isValidFinalSyllable(state) {
        matched += 1
      }
    }
    let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
    print(
      String(
        format: "[CaffeeEnginePerf] %d syllables parsed+transformed+validated in %.2f ms (%.3f µs/syllable)",
        preencoded.count, elapsedMs, (elapsedMs * 1000.0) / Double(preencoded.count)
      )
    )
    XCTAssertEqual(matched, preencoded.count)
    XCTAssertLessThan(elapsedMs, 2_000.0, "Full corpus should run well under 2s even in debug")
  }
}
