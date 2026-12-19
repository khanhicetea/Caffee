//
//  RegressionTests.swift
//  CaffeeTests
//

import CoreGraphics
import XCTest

@testable import Caffee

final class RegressionTests: EngineTestCase {

  /// Test case: typing common greeting
  func testRegressionXinChao() throws {
    XCTAssertEqual(transform_text_telex(for: "xin chaof"), "xin chào")
    XCTAssertEqual(transform_text_vni(for: "xin cha2o"), "xin chào")
  }

  /// Test case: typing "tất cả"
  func testRegressionTatCa() throws {
    XCTAssertEqual(transform_text_telex(for: "taats car"), "tất cả")
    XCTAssertEqual(transform_text_vni(for: "ta61t ca3"), "tất cả")
  }

  /// Test case: typing "các bạn"
  func testRegressionCacBan() throws {
    XCTAssertEqual(transform_text_telex(for: "cacs banj"), "các bạn")
    XCTAssertEqual(transform_text_vni(for: "ca1c ba5n"), "các bạn")
  }

  /// Test case: typing "không" - multiple valid approaches
  func testRegressionKhong() throws {
    XCTAssertEqual(transform_text_telex(for: "khoong"), "không")  // oo=ô, no tone = ngang
    XCTAssertEqual(transform_text_vni(for: "kho6ng"), "không")
  }

  /// Test case: sentences with mixed content
  func testRegressionMixedSentence() throws {
    let telex = transform_text_telex(for: "toi yeeu vieejt nam")
    XCTAssertEqual(telex, "toi yêu việt nam")

    let vni = transform_text_vni(for: "toi ye6u vie65t nam")
    XCTAssertEqual(vni, "toi yêu việt nam")
  }

  func testBugTesst() throws {
    let inputProcessor = InputProcessor(method: .telex)
    inputProcessor.push(char: "t")
    inputProcessor.push(char: "e")
    inputProcessor.push(char: "s")
    XCTAssertEqual(inputProcessor.wordBuffer.transformed, "té")
    inputProcessor.push(char: "s")
    XCTAssertEqual(inputProcessor.wordBuffer.transformed, "tes")
    XCTAssertTrue(inputProcessor.wordBuffer.stopProcessing)
    inputProcessor.push(char: "t")
    XCTAssertEqual(inputProcessor.wordBuffer.transformed, "test")
  }

  func testBugTesstBackspace() throws {
    let inputProcessor = InputProcessor(method: .telex)
    inputProcessor.push(char: "t")
    inputProcessor.push(char: "e")
    inputProcessor.push(char: "s")
    inputProcessor.push(char: "s")
    XCTAssertEqual(inputProcessor.wordBuffer.transformed, "tes")
    XCTAssertTrue(inputProcessor.wordBuffer.stopProcessing)
    inputProcessor.push(char: "t")
    XCTAssertEqual(inputProcessor.wordBuffer.transformed, "test")

    // Backspace from "test"
    let _ = inputProcessor.pop()
    XCTAssertEqual(inputProcessor.wordBuffer.transformed, "tes")
    XCTAssertTrue(inputProcessor.wordBuffer.stopProcessing)
  }

  // MARK: - review-engine.md

  /// Horning u and o separately must keep both horns (#1), and a horn typed on u stays visible
  /// once o follows (#9).
  func testHornOnEachVowel() {
    for (keys, expected) in [
      ("dduwowcj", "được"), ("nguwowif", "người"), ("thuwowngr", "thưởng"),
      ("chuwowng", "chương"), ("ruwowuj", "rượu"), ("tuwo", "tươ"), ("tuwowi", "tươi"),
      // Without a horn on u, an open "uo" only horns the o, and ww still cancels.
      ("thuowr", "thuở"), ("huow", "huơ"), ("huoww", "huow"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex), expected, keys)
    }
    for (keys, expected) in [
      ("u7o7ng", "ương"), ("d9u7o7c5", "được"), ("tu7o", "tươ"), ("thuo73", "thuở"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .vni), expected, keys)
    }
  }

  /// Backspace in a recovered word removes exactly one character (#2, #5).
  func testBackspaceInRecoveredWord() {
    for (keys, expected) in [
      ("texting<", "textin"), ("based<", "base"), ("based<<", "bas"), ("based<<<<<", ""),
      ("tieenss<", "tiên"), ("tesst<", "tes"),
      // Recovery caused by the last key still rolls back to the Vietnamese word.
      ("base<", "bá"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex), expected, keys)
    }
    XCTAssertEqual(typeOnScreen("a1b<", method: .vni), "á")
  }

  /// Cancelling one mark with a double key keeps every other mark (#3).
  func testCancellingOneMarkKeepsTheOthers() {
    for (keys, expected) in [
      ("tieenss", "tiêns"), ("tieengss", "tiêngs"), ("dduowngff", "đươngf"),
      ("ddaayss", "đâys"), ("aaa", "aa"), ("ddd", "dd"), ("uww", "uw"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex), expected, keys)
    }
    for (keys, expected) in [
      ("d9uo7ng22", "đương2"), ("tie6ng11", "tiêng1"), ("a66", "a6"), ("d99", "d9"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .vni), expected, keys)
    }
  }

  /// Syllables ending in c, ch, p, t only take sắc or nặng (#4).
  func testStopFinalOnlyTakesSacOrNang() {
    for keys in ["text", "next", "texts", "hocf", "matr"] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex), keys, keys)
    }
    XCTAssertEqual(typeOnScreen("hocj", method: .telex), "học")
    XCTAssertEqual(typeOnScreen("tieets", method: .telex), "tiết")
    XCTAssertEqual(typeOnScreen("ho2c", method: .vni), "ho2c")
  }

  /// A doubled vowel after a lowercase one still makes a circumflex (#7).
  func testMixedCaseDoubleVowel() {
    XCTAssertEqual(typeOnScreen("aA", method: .telex), "â")
    XCTAssertEqual(typeOnScreen("Aa", method: .telex), "Â")
  }

  /// Marks that land on a vowel no Vietnamese syllable has, and onsets that cannot precede the
  /// vowel, recover to the raw keys (#8, #10).
  func testInvalidMarkedNucleiAndOnsetsRecover() {
    for keys in ["hoaa", "oee", "chaoo", "qas", "ghas", "nghoj", "auw", "huyw"] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex), keys, keys)
    }
    // Place names spelled with k before a/o keep working.
    XCTAssertEqual(typeOnScreen("Kanj", method: .telex), "Kạn")
    XCTAssertEqual(typeOnScreen("ghes", method: .telex), "ghé")
    XCTAssertEqual(typeOnScreen("nghix", method: .telex), "nghĩ")
    XCTAssertEqual(typeOnScreen("gio6ng1", method: .vni), "giống")
  }

  // MARK: - bug-audit-and-plan.md

  /// Backspace must clear gachD and any diacritic that no longer applies to the remaining vowels.
  func testPopResetsStaleDiacriticsAndGachD() {
    for (keys, expected) in [
      ("dd<di", "di"),
      ("dd<a<di", "di"),
      ("toaw<a", "toa"),
      ("tiee<as", "tía"),
      ("huow<", "hu"),
      ("tuwo<", "tư"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex), expected, keys)
    }
    XCTAssertEqual(typeOnScreen("d9<di", method: .vni), "di")
  }

  /// Space then Backspace back into a recovered/raw word must preserve raw mode and screen text.
  func testSpaceBackspaceOnRecoveredWordPreservesRawState() {
    for (keys, expected) in [
      ("text <s", "texts"),
      ("based <s", "baseds"),
      ("tieenss <s", "tiênss"),
      ("text <<", "tex"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex), expected, keys)
    }
  }

  /// Telex must allow the "oao" triphthong without turning the second "o" into a circumflex.
  func testTelexTriphthongOao() {
    for (keys, expected) in [
      ("ngoao", "ngoao"),
      ("ngoaof", "ngoào"),
      ("ngoaos", "ngoáo"),
      ("oaof", "oào"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex), expected, keys)
    }
  }

  /// With spelling check disabled, VNI (like Telex) ignores mark keys once conLai is non-empty.
  func testVNIUncheckedIgnoresMarksAfterConLai() {
    let unchecked = EngineConfig(spellingCheck: false)
    XCTAssertEqual(typeOnScreen("ab1", method: .vni, config: unchecked), "ab1")
    XCTAssertEqual(typeOnScreen("abs", method: .telex, config: unchecked), "abs")
  }

  /// Deleting out of a recovered typo back to a valid Vietnamese prefix re-engages Vietnamese
  /// typing instead of staying stuck in raw mode (`lfa <<<af` -> `là`).
  func testBackspaceOutOfRecoveredWordReengagesVietnameseOnValidPrefix() {
    for (keys, expected) in [
      ("lfa<<af", "là"),
      ("lfa <<<af", "là"),
      ("thfi<<if", "thì"),
      ("cugn<<ngx", "cũng"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex), expected, keys)
    }
  }

  // MARK: - Phase 1 Engine Optimization

  /// Mark cancellation must work after Backspace and when mark keys are non-adjacent.
  func testStateDrivenMarkCancellationAfterBackspaceAndNonAdjacent() {
    for (keys, expected) in [
      // After Backspace
      ("tieen<e", "tiee"),
      ("tasn<s", "tas"),
      ("dda<d", "dd"),
      ("tawm<w", "taw"),
      ("tuwo<w", "tuw"),
      // Non-adjacent repeated mark keys
      ("tasns", "tans"),
      ("taasns", "tâns"),
      ("tooio", "toio"),
      ("ddid", "did"),
      ("ddangsd", "dángd"),
      ("tawmw", "tamw"),
      ("tawmsw", "támw"),
      ("tuwoww", "tuow"),
      ("tuowiw", "tuoiw"),
      // WordBuffer.pop() preserves mark key history for subsequent recovery
      ("tieen<b", "tieeb"),
      ("tasn<b", "tasb"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex), expected, keys)
    }

    for (keys, expected) in [
      ("tie6n<6", "tie6"),
      ("ta1n<1", "ta1"),
      ("d9a<9", "d9"),
      ("ta1n1", "tan1"),
      ("to6i6", "toi6"),
      ("d9i9", "di9"),
      ("ta8m8", "tam8"),
      ("u77", "u7"),
      ("o77", "o7"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .vni), expected, keys)
    }
  }

  /// Telex `oo` rime (`soóc`, `boóng`, `xoòng`, `xoong`) while keeping `ooo` → `oo` and `oooo` → `oooo`.
  func testTelexDoubleORime() {
    for (keys, expected) in [
      ("ooo", "oo"),
      ("oooo", "oooo"),
      ("sooo", "soo"),
      ("booo", "boo"),
      ("xooo", "xoo"),
      ("sooocs", "soóc"),
      ("sooosc", "soóc"),
      ("booongs", "boóng"),
      ("xooong", "xoong"),
      ("xooongf", "xoòng"),
      ("booong", "boong"),
      ("sooot", "sooot"),
      ("soooo", "soooo"),
      ("sooo<o", "sô"),
      ("soooc<ng", "soong"),
      ("booocss", "boocs"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex), expected, keys)
    }
  }

  /// Linguistic fixes: no `io` diphthong, `quỵu`, `yểng`/`loẻng`/`xoẻng`, and `c`/`ng` onset rules.
  func testLinguisticFixes() {
    for (keys, expected) in [
      // Removed "io" diphthong while keeping "gi" + "o"
      ("bios", "bios"),
      ("kios", "kios"),
      ("tios", "tios"),
      ("giof", "giò"),
      ("giofn", "giòn"),
      ("gioongs", "giống"),
      // "quỵu" without accepting bare "yu"
      ("quyu", "quyu"),
      ("quyuj", "quỵu"),
      ("QUYUJ", "QUỴU"),
      ("quyj" + "u", "quỵu"),
      ("tyus", "tyus"),
      ("yus", "yus"),
      ("quyun", "quyun"),
      // "yê"/"ye" + "ng" and "oe" + "ng"
      ("yeengr", "yểng"),
      ("loengr", "loẻng"),
      ("xoengr", "xoẻng"),
      // Onset+vowel rules: c before e/ê/i/y, ng before e/ê/i
      ("ces", "ces"),
      ("cer", "cer"),
      ("cix", "cix"),
      ("cys", "cys"),
      ("nges", "nges"),
      ("ngir", "ngir"),
      ("ce<as", "cá"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex), expected, keys)
    }

    for (keys, expected) in [
      ("quyu5", "quỵu"),
      ("ye6ng3", "yểng"),
      ("loeng3", "loẻng"),
      ("ci1", "ci1"),
      ("nge1", "nge1"),
      ("gio6ng1", "giống"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .vni), expected, keys)
    }
  }

  /// Tone removal keys: Telex `z`/`Z` and VNI `0`.
  func testToneRemovalKeysZAndZero() {
    for (keys, expected) in [
      ("masz", "ma"),
      ("maszz", "maz"),
      ("MASZ", "MA"),
      ("MASZZ", "MAZ"),
      ("tooisz", "tôi"),
      ("tooiszz", "tôiz"),
      ("hoofz", "hô"),
      ("hoofzz", "hôz"),
      ("dduowcjz", "đươc"),
      ("dduowcjzz", "đươcz"),
      ("hoofzs", "hố"),
      ("masz<", "m"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex), expected, keys)
    }

    // Without an active tone, z acts as a normal character
    XCTAssertEqual(
      typeOnScreen("zalo", method: .telex, config: EngineConfig(allowForeignConsonants: true)),
      "zalo")
    XCTAssertEqual(
      typeOnScreen("zas", method: .telex, config: EngineConfig(allowForeignConsonants: true)),
      "zá")
    XCTAssertEqual(
      typeOnScreen("zas", method: .telex, config: EngineConfig(allowForeignConsonants: false)),
      "zas")

    for (keys, expected) in [
      ("ma10", "ma"),
      ("ma100", "ma0"),
      ("to6i10", "tôi"),
      ("to6i100", "tôi0"),
      ("d9uo7c50", "đươc"),
      ("d9uo7c500", "đươc0"),
      ("ma0", "ma0"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .vni), expected, keys)
    }
  }

  /// Telex standalone `w → ư`, double `ww → w`, backspace, English word recovery, and config toggle.
  func testTelexStandaloneW() {
    for (keys, expected) in [
      ("w", "ư"),
      ("W", "Ư"),
      ("tw", "tư"),
      ("TW", "TƯ"),
      ("twf", "từ"),
      ("ngw", "ngư"),
      ("chw", "chư"),
      ("ddw", "đư"),
      ("cw", "cư"),
      ("twowngf", "tường"),
      ("ww", "w"),
      ("WW", "W"),
      ("tww", "tw"),
      ("ngww", "ngw"),
      ("ddww", "đw"),
      // Backspace cleans up standalone w without leaving stale horn
      ("w<", ""),
      ("tw<", "t"),
      ("tw<a", "ta"),
      // Invalid onsets before ư do not trigger standalone w
      ("qw", "qw"),
      ("quw", "quw"),
      ("ghw", "ghw"),
      ("nghw", "nghw"),
      // English words recover cleanly to raw ASCII
      ("wifi", "wifi"),
      ("window", "window"),
      ("while", "while"),
      ("web", "web"),
      ("word", "word"),
      ("swift", "swift"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex), expected, keys)
    }

    // With allowForeignConsonants = true, standalone w still works and English words still recover
    let withForeign = EngineConfig(allowForeignConsonants: true)
    for (keys, expected) in [
      ("w", "ư"),
      ("ww", "w"),
      ("wifi", "wifi"),
      ("window", "window"),
      ("while", "while"),
      ("web", "web"),
      ("word", "word"),
      ("swift", "swift"),
    ] {
      XCTAssertEqual(typeOnScreen(keys, method: .telex, config: withForeign), expected, keys)
    }

    // Disabled via config
    let disabled = EngineConfig(telexStandaloneW: false)
    XCTAssertEqual(typeOnScreen("w", method: .telex, config: disabled), "w")
    XCTAssertEqual(typeOnScreen("tw", method: .telex, config: disabled), "tw")
  }

  // MARK: - Phase 2: Commit-Time Validation & Multi-Word Backspace

  /// Drives `InputProcessor.handleInputEvent` with a simulated screen (`<` = Backspace,
  /// `\n` = Enter, `\t` = Tab, `" "` = Space, other chars = system-resolved text).
  private func simulateEvents(
    _ sequence: String,
    method: TypingMethods = .telex,
    config: EngineConfig = EngineConfig()
  ) -> String {
    let sender = MockReplacementSender()
    let processor = InputProcessor(
      method: method,
      replacementSender: sender,
      selectionDetector: MockSelectionDetector(hasSelection: false),
      config: config
    )
    var screen: [Character] = []

    for ch in sequence {
      let callsBefore = sender.replacementCalls.count
      let event: KeyboardInputEvent
      switch ch {
      case " ": event = .keyCode(49)
      case "\n": event = .keyCode(36)
      case "\t": event = .keyCode(48)
      case "<": event = .keyCode(51)
      default:
        var ev = KeyboardInputEvent.keyCode(0)
        ev.character = ch
        ev.resolvedFromSystem = true
        event = ev
      }

      let result = processor.handleInputEvent(event)
      for call in sender.replacementCalls[callsBefore...] {
        screen.removeLast(min(call.backspaceCount, screen.count))
        screen.append(contentsOf: call.diffChars)
      }
      if result == .passThrough {
        if ch == "<" {
          _ = screen.popLast()
        } else {
          screen.append(ch)
        }
      }
    }
    return String(screen)
  }

  func testCommitTimeAutoRestoreEnglishWordsOnSpaceAndPunctuation() {
    let words = [
      "user", "use", "lies", "tier", "dies", "ties", "pies", "vies",
      "yes", "yets", "cues", "dues", "hues", "rues", "trues", "duos",
      "more", "core", "bore", "sore", "gore", "pore",
      "rose", "nose", "pose", "dose", "goes",
      "root", "boot", "loop", "loot", "toot",
      "beep", "deep", "keep", "meet", "beet", "peep", "seep", "coop", "hoop",
    ]
    for word in words {
      for boundary in [" ", ",", "."] {
        XCTAssertEqual(
          simulateEvents(word + boundary),
          word + boundary,
          "Expected commit-time restore for \(word)\(boundary)")
      }
    }

    // Foreign-onset English words when allowForeignConsonants is enabled
    let foreignConfig = EngineConfig(allowForeignConsonants: true)
    for word in ["foot", "feet", "foes"] {
      for boundary in [" ", ",", "."] {
        XCTAssertEqual(
          simulateEvents(word + boundary, config: foreignConfig),
          word + boundary,
          "Expected commit-time restore with foreign onsets for \(word)\(boundary)")
      }
    }
  }

  func testCommitTimeDoesNotDisturbValidVietnameseWords() {
    let validCases: [(keys: String, expected: String)] = [
      ("loes ", "lóe "),
      ("hoef ", "hòe "),
      ("khoer ", "khỏe "),
      ("nhoef ", "nhòe "),
      ("xoef ", "xòe "),
      ("toef ", "tòe "),
      ("choes ", "chóe "),
      ("ngoeof ", "ngoèo "),
      ("ddoef ", "đòe "),
      ("giemf ", "gièm "),
      ("giepj ", "giẹp "),
      ("gieengs ", "giếng "),
      ("gieets ", "giết "),
      ("thuowr ", "thuở "),
      ("huow ", "huơ "),
      ("quyuj ", "quỵu "),
      ("yeengr ", "yểng "),
      ("loengr ", "loẻng "),
      ("xoengr ", "xoẻng "),
      ("sooocs ", "soóc "),
      ("booong ", "boong "),
      ("xooong ", "xoong "),
      ("booongs ", "boóng "),
      ("xooongf ", "xoòng "),
      ("mooocs ", "moóc "),
      ("Kanj ", "Kạn "),
      ("Kon ", "Kon "),
      ("buyts ", "buýt "),
      ("tuyps ", "tuýp "),
      ("phuy ", "phuy "),
      ("voan ", "voan "),
      ("twf ", "từ "),
      ("ngw ", "ngư "),
      ("ddw ", "đư "),
      ("ow ", "ơ "),
      ("uw ", "ư "),
      ("quay ", "quay "),
      ("thuee ", "thuê "),
      ("hueej ", "huệ "),
      ("quee ", "quê "),
      // Explicit double-o unlock (`ooo` -> `oo`, `sooo` -> `soo`) must stay untouched
      ("ooo ", "oo "),
      ("sooo ", "soo "),
    ]
    for item in validCases {
      XCTAssertEqual(simulateEvents(item.keys), item.expected, item.keys)
    }
  }

  func testCommitTimeRestoreDisabledByConfig() {
    let noRestore = EngineConfig(restoreInvalidWordOnSpace: false)
    XCTAssertEqual(simulateEvents("user ", config: noRestore), "ủe ")
    XCTAssertEqual(simulateEvents("more ", config: noRestore), "mỏe ")
    XCTAssertEqual(simulateEvents("root ", config: noRestore), "rôt ")

    let noSpellCheck = EngineConfig(spellingCheck: false)
    XCTAssertEqual(simulateEvents("user ", config: noSpellCheck), "ủe ")
    XCTAssertEqual(simulateEvents("more ", config: noSpellCheck), "mỏe ")
    XCTAssertEqual(simulateEvents("root ", config: noSpellCheck), "rôt ")
  }

  func testMultiWordBackspaceHistoryEditing() {
    // 1. Backspace across 3+ words: "xin chào các bạn" -> delete "bạn", step into "các", edit to "cả"
    XCTAssertEqual(
      simulateEvents("xin chaof cacs banj<<<<<r"),
      "xin chào cả")

    // 2. Backspace across 2 full words back into "chào" and edit to "chá"
    // "xin chào các bạn" -> 3 (bạn) + 1 (space) + 3 (các) + 1 (space) + 1 (o) = 9 backspaces, then 's'
    XCTAssertEqual(
      simulateEvents("xin chaof cacs banj<<<<<<<<<s"),
      "xin chá")

    // 3. Punctuation + space: "chào, " -> ⌫ deletes space, ⌫ deletes comma & restores "chào",
    //    ⌫ deletes 'o' ("chà"), 's' changes tone to "chá"
    XCTAssertEqual(
      simulateEvents("chaof, <<<s"),
      "chá")

    // 4. Multiple spaces: "chào  " -> 2 backspaces delete both spaces & restore "chào", then ⌫ + s
    XCTAssertEqual(
      simulateEvents("chaof  <<<s"),
      "chá")
  }
}
