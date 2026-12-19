//
//  EngineConfigTests.swift
//  CaffeeTests
//

import XCTest

@testable import Caffee

final class EngineConfigTests: XCTestCase {

  /// Types `keys` as one word and returns the on-screen text.
  private func type(_ keys: String, method: TypingMethods = .telex, config: EngineConfig)
    -> String
  {
    let processor = InputProcessor(method: method, config: config)
    keys.forEach { processor.push(char: $0) }
    return processor.wordBuffer.transformed
  }

  // MARK: - Foreign consonants

  func testForeignConsonantsFollowTheConfig() {
    let off = EngineConfig(allowForeignConsonants: false)
    let on = EngineConfig(allowForeignConsonants: true)
    XCTAssertEqual(type("zas", config: off), "zas")
    XCTAssertEqual(type("fair", config: off), "fair")
    XCTAssertEqual(type("zas", config: on), "zá")
    XCTAssertEqual(type("fair", config: on), "fải")
  }

  func testTwoConfigsCoexist() {
    // Regression for the old global `PhuAmDau`: one process, two different configs.
    let a = InputProcessor(method: .telex, config: EngineConfig(allowForeignConsonants: true))
    let b = InputProcessor(method: .telex, config: EngineConfig(allowForeignConsonants: false))
    "zas".forEach {
      a.push(char: $0)
      b.push(char: $0)
    }
    XCTAssertEqual(a.wordBuffer.transformed, "zá")
    XCTAssertEqual(b.wordBuffer.transformed, "zas")
  }

  func testChangingConfigStartsAFreshWord() {
    let processor = InputProcessor(method: .telex)
    "vie".forEach { processor.push(char: $0) }
    processor.changeEngineConfig(EngineConfig(tonePlacement: .secondVowel))
    XCTAssertTrue(processor.wordBuffer.keys.isEmpty)
    XCTAssertEqual(processor.wordBuffer.wordState.config.tonePlacement, .secondVowel)
  }

  // MARK: - Tone placement

  func testTonePlacementOnOpenGlides() {
    let first = EngineConfig(tonePlacement: .firstVowel)
    let second = EngineConfig(tonePlacement: .secondVowel)
    let cases: [(keys: String, first: String, second: String)] = [
      ("hoaf", "hòa", "hoà"),
      ("thuyr", "thủy", "thuỷ"),
      ("khoer", "khỏe", "khoẻ"),
      ("hoas", "hóa", "hoá"),
      ("tuyf", "tùy", "tuỳ"),
    ]
    for item in cases {
      XCTAssertEqual(type(item.keys, config: first), item.first, item.keys)
      XCTAssertEqual(type(item.keys, config: second), item.second, item.keys)
    }
  }

  func testTonePlacementDoesNotAffectOtherSyllables() {
    // Closed syllables, marked vowels, diphthongs and triphthongs are the same in both styles.
    XCTAssertEqual(type("dduwowcj", config: EngineConfig()), "được")
    for keys in ["hoanf", "toans", "tieengs", "maij", "meof", "ngoaif", "quys", "muaf", "dduwowcj"]
    {
      XCTAssertEqual(
        type(keys, config: EngineConfig(tonePlacement: .firstVowel)),
        type(keys, config: EngineConfig(tonePlacement: .secondVowel)),
        keys)
    }
  }

  // MARK: - Spelling check

  func testSpellingCheckOffAlwaysAppliesMarks() {
    let checked = EngineConfig(spellingCheck: true)
    let unchecked = EngineConfig(spellingCheck: false)
    // "ai" cannot take a final "m": with checking the word comes back unchanged.
    XCTAssertEqual(type("aims", config: checked), "aims")
    // Without the check the tone key is applied anyway.
    XCTAssertNotEqual(type("aims", config: unchecked), "aims")
    // Without the check a digit is printed raw but the tone already typed stays.
    XCTAssertEqual(type("as1", config: unchecked), "á1")
    XCTAssertEqual(type("tas1", config: unchecked), "tá1")
    // Valid Vietnamese is unaffected by the switch.
    XCTAssertEqual(type("tieengs", config: unchecked), "tiếng")
  }

  // MARK: - Flat Case-Insensitive ASCII Trie & Parser

  func testFlatASCIITrieHandlesMixedCaseWithoutVariantExplosion() {
    let onsetTrie = TiengViet.phuAmDauTrie(allowForeign: false)
    XCTAssertEqual(onsetTrie.findLongestPrefix(in: "nGH"), "nGH")
    XCTAssertEqual(onsetTrie.findLongestPrefix(in: "TrUOWNG"), "Tr")
    XCTAssertEqual(TiengViet.NguyenAmTrie.findLongestPrefix(in: "uOI"), "uOI")
    XCTAssertEqual(TiengViet.PhuAmCuoiTrie.findLongestPrefix(in: "Nh"), "Nh")

    let parsed = TiengVietParser.parse(Array("TUOi"))
    XCTAssertEqual(parsed.onset, .t)
    XCTAssertEqual(parsed.nucleus, .uoi)
    XCTAssertTrue(parsed.chuaNguyenAmUO)
    XCTAssertLessThan(onsetTrie.nodeCount, 40)
  }

  func testFlatASCIITriePrefersLongestPrefix() {
    let onsetTrie = TiengViet.phuAmDauTrie(allowForeign: false)
    XCTAssertEqual(onsetTrie.findLongestPrefix(in: "nghia"), "ngh")
    XCTAssertEqual(onsetTrie.findLongestPrefix(in: "ngay"), "ng")
    XCTAssertEqual(TiengViet.NguyenAmTrie.findLongestPrefix(in: "uoi"), "uoi")
    XCTAssertEqual(TiengViet.PhuAmCuoiTrie.findLongestPrefix(in: "ng"), "ng")
  }

  func testTelexStandaloneWFollowsConfig() {
    let on = EngineConfig(telexStandaloneW: true)
    let off = EngineConfig(telexStandaloneW: false)
    XCTAssertEqual(type("w", config: on), "ư")
    XCTAssertEqual(type("W", config: on), "Ư")
    XCTAssertEqual(type("tw", config: on), "tư")
    XCTAssertEqual(type("w", config: off), "w")
    XCTAssertEqual(type("W", config: off), "W")
    XCTAssertEqual(type("tw", config: off), "tw")
  }

  func testMixedCaseSyllablesStillParse() {
    let config = EngineConfig()
    XCTAssertEqual(type("NGHIEEMJ", config: config), "NGHIỆM")
    XCTAssertEqual(type("TrUOWNGf", config: config), "TrƯỜNG")
  }
}
