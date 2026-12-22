//
//  EnglishTelexAutoFix.swift
//  Caffee
//
//  Deterministic smart engine that restores the 3,000 most common English words
//  when typed in Telex, ONLY if the Telex-transformed output has no meaning in Vietnamese.
//

import Foundation

/// Thread-safe, zero-allocation hot-path matcher for restoring common English words
/// mangled by Telex (such as `office → ofice`, `different → diferent`, `for → fỏ`,
/// `password → pasword`, `door → dổ`, `possible → posible`) while strictly preserving
/// any Telex output that is a meaningful Vietnamese word (`car → cả`, `sex → sẽ`,
/// `there → thể`, `these → thế`, `been → bên`, `teen → tên`, `did → đi`, `its → ít`, etc.).
final class EnglishTelexAutoFixEngine: Sendable {
  /// Curated 3,000 most common English words (lowercase ASCII).
  let englishWords: Set<String>

  private let lm: CompactTrigramLM?

  /// Fallback set of meaningful Vietnamese syllables that collide with common English Telex
  /// keystrokes, used as a safety net whenever the bundled `.cflm` Vietnamese lexicon is absent.
  private static let fallbackVietnameseProtected: Set<String> = [
    "á", "ả", "ải", "ảm", "ây",
    "bả", "bát", "bê", "bể", "bề", "bên", "bét", "bói", "bõ", "bơ", "bú", "bút",
    "cả", "cá", "cát", "chả", "cơ", "cót", "cút",
    "dáy", "dơn", "đi", "đin",
    "gá", "gút",
    "há", "hải", "hán", "hát", "hẻo", "hí", "hít", "hơ", "hót", "hút",
    "í", "ì", "ín", "ít",
    "lá", "lát", "lẩu", "lê", "lét", "lít", "ló", "lơ", "lót",
    "mả", "mã", "mát", "mảy", "mây", "môn", "mót", "mút", "mỹ",
    "nét", "nỏ", "nôn", "nơ", "nút",
    "ỏ", "ơn", "ốp",
    "phốt",
    "quên",
    "rát", "rét", "rôm", "rót", "rơ", "rút",
    "sá", "sẽ", "sê", "sên", "sến", "sét", "sỉ", "sĩ", "sóng",
    "tả", "tã", "tém", "tên", "tét", "thế", "thể", "thêm", "thí", "thú", "tô", "tơ", "tơn",
    "trê", "trút",
    "ú", "úa", "úp", "ứa", "ươn", "ưởng",
    "vát", "vét", "vía", "víu",
  ]

  init(englishWords: Set<String>, languageModel: CompactTrigramLM? = nil) {
    self.englishWords = englishWords
    self.lm = languageModel
  }

  /// Loads `english-top-3000.txt` from `bundle` (defaults to `Bundle.main`).
  static func loadBundled(
    in bundle: Bundle = .main,
    languageModel: CompactTrigramLM? = nil
  ) -> EnglishTelexAutoFixEngine? {
    let url =
      bundle.url(forResource: "english-top-3000", withExtension: "txt")
      ?? bundle.url(
        forResource: "english-top-3000", withExtension: "txt", subdirectory: "Resources")
    guard let url else { return nil }
    do {
      return try EnglishTelexAutoFixEngine(contentsOf: url, languageModel: languageModel)
    } catch {
      Log.smart.error("Failed to load bundled english-top-3000.txt: \(String(describing: error))")
      return nil
    }
  }

  convenience init(contentsOf url: URL, languageModel: CompactTrigramLM? = nil) throws {
    let raw = try String(contentsOf: url, encoding: .utf8)
    let words = Self.parseWordList(raw)
    self.init(englishWords: words, languageModel: languageModel)
  }

  static func parseWordList(_ content: String) -> Set<String> {
    var set = Set<String>()
    set.reserveCapacity(3_072)
    content.enumerateLines { line, _ in
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return }
      set.insert(trimmed)
    }
    return set
  }

  var wordCount: Int { englishWords.count }

  /// Returns `true` if `word` (after NFC + canonical tone/spelling normalization)
  /// is a meaningful Vietnamese word that must NOT be rewritten to English.
  func isMeaningfulVietnamese(_ word: String) -> Bool {
    let canonical = CompactTrigramLM.canonicalize(word)
    guard !canonical.isEmpty else { return false }
    if let lm {
      return lm.isVietnamese(canonical)
    }
    return Self.fallbackVietnameseProtected.contains(canonical)
  }

  /// Evaluates whether `(wordOutput, rawKeys)` at a word boundary should be restored
  /// back to the raw English word typed in Telex.
  ///
  /// Guarantees:
  /// - Only activates for `typingMethod == .telex`.
  /// - Only activates when Telex actually altered the typed keystrokes (`rawKeys != wordOutput`).
  /// - Only activates when `rawKeys` (lowercased) is in the 3,000 common English words list.
  /// - Never alters a word whose Telex output has meaning in Vietnamese.
  /// - Verifies that replaying `rawKeys` through Telex with `engineConfig` actually produces
  ///   `wordOutput`, preventing mismatches after mid-word manual edits.
  /// - Preserves the exact capitalization typed by the user (`Office`, `DIFFERENT`, `for`).
  func match(
    wordOutput: String,
    rawKeys: String,
    typingMethod: TypingMethods,
    engineConfig: EngineConfig
  ) -> String? {
    guard typingMethod == .telex else { return nil }
    guard !rawKeys.isEmpty, !wordOutput.isEmpty, rawKeys != wordOutput else { return nil }
    guard (2...20).contains(rawKeys.count) else { return nil }
    guard rawKeys.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
    guard PrivacyGate.isSafeWordToken(rawKeys) else { return nil }

    let rawLower = rawKeys.lowercased()
    guard englishWords.contains(rawLower) else { return nil }

    let outputNFC = wordOutput.precomposedStringWithCanonicalMapping
    guard !isMeaningfulVietnamese(outputNFC) else { return nil }

    // Verify exact Telex replay consistency so mid-word edits cannot cause spurious rewrites.
    let replayed = Self.simulateTelex(rawLower, config: engineConfig)
    guard replayed == outputNFC.lowercased() else { return nil }

    return rawKeys
  }

  /// Replays an ASCII lowercase keystroke sequence through `Telex` using `WordBuffer` semantics.
  static func simulateTelex(_ rawLower: String, config: EngineConfig) -> String {
    let engine = Telex()
    var state = TiengVietState.empty(config: config)
    var keys: [Character] = []
    keys.reserveCapacity(rawLower.count)
    var stopProcessing = false
    var transformed = ""
    transformed.reserveCapacity(rawLower.count)

    for ch in rawLower {
      if stopProcessing {
        keys.append(ch)
        transformed.append(ch)
        continue
      }
      keys.append(ch)
      switch engine.push(char: ch, state: state) {
      case .insertRaw(let next), .applyMark(let next):
        state = next
        transformed = state.transformed
      case .toggleToRaw(let next):
        state = next
        stopProcessing = true
        transformed = state.transformed
      case .recover(let next):
        state = next
        stopProcessing = true
        transformed = String(keys)
      }
    }
    return transformed.precomposedStringWithCanonicalMapping
  }
}
