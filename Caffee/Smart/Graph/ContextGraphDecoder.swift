//
//  ContextGraphDecoder.swift
//  Caffee
//
//  2-word context (trigram) probabilistic decoding graph with temperature-calibrated
//  confidence threshold (>= 95%), two-regime gating (Non-word vs Real-word),
//  app-domain awareness, and Zero-Diary personal feedback suppression.
//

import Defaults
import Foundation

/// How aggressively the 2-word probabilistic context graph auto-corrects without explicit rules.
enum ContextGraphMode: String, CaseIterable, Defaults.Serializable, Sendable {
  /// Disabled — only explicit Smart Rules (macros / approved rules) apply.
  case off
  /// Regime A only: fixes invalid syllables (non-words) and Eng-Vi collisions at >= 95% confidence.
  case safe
  /// Regime A + Regime B: also fixes valid-syllable context errors (`đi hộc → đi học`) at >= 97.5%.
  case balanced

  var title: String {
    switch self {
    case .off: return "Tắt"
    case .safe: return "An toàn (sai chính tả)"
    case .balanced: return "Thông minh (cả ngữ cảnh)"
    }
  }

  var subtitle: String {
    switch self {
    case .off: return "Chỉ dùng từ thay thế thủ công"
    case .safe: return "Sửa từ sai chính tả & Anh–Việt (≥ 95%)"
    case .balanced: return "Gồm cả lỗi sai dấu/từ theo 2 từ trước"
    }
  }
}

/// 2-word left context carried strictly in RAM (Zero-Diary: never persisted as sentences).
struct GraphContext: Equatable, Sendable {
  let prev2: String?
  let prev1: String?
  let atSentenceStart: Bool
  let appBundleId: String

  static let empty = GraphContext(prev2: nil, prev1: nil, atSentenceStart: true, appBundleId: "")
}

/// Calibrated hyperparameters for the Noisy-Channel 2-word decoding graph.
struct ContextGraphParameters: Equatable, Sendable {
  /// Weight on keystroke channel `log10 P_key(O_t | c)`.
  var keyWeight: Float = 1.0
  /// Weight on language model `log10 P_LM(c | w_{t-2}, w_{t-1})`.
  var lmWeight: Float = 1.0
  /// Softmax temperature in natural-log space (calibrated so `p >= 0.95` matches >= 95% precision).
  var temperature: Float = 1.05
  /// Minimum calibrated posterior for Regime A (non-word & Eng-Vi invalid-VI rescue).
  var nonWordThreshold: Float = 0.95
  /// Minimum calibrated posterior for Regime B (real-word Vietnamese/English substitution).
  var realWordThreshold: Float = 0.975
  /// Minimum probability margin `P(top1) - P(top2)` to avoid ambiguous ties.
  var minMargin: Float = 0.85
  /// Minimum LM log10 gain `log10 P_LM(c*) - log10 P_LM(keep)` required for Regime B real-word fixes.
  var realWordMinLMGain: Float = 2.60
  /// Corpus-balance compensation for English raw-rescue (English is ~11.5% of the combined corpus).
  var engRescueCorpusCompensation: Float = 0.75
  /// OOV null-hypothesis (`H_keep`) base score for pure-ASCII OOV tokens in natural-text apps (protects rare names/slang).
  var oovKeepBaseNatural: Float = -5.45
  /// OOV null-hypothesis (`H_keep`) base score for pure-ASCII tokens carrying unmistakable mangled IME signatures (`phuowngg`, `ddagn`, `ddugns`, `fgox`).
  var oovKeepBaseMangledIME: Float = -8.15
  /// OOV null-hypothesis (`H_keep`) base score for phonologically invalid marked-Vietnamese tokens (`khôgn`, `đượcc`, `chúgn`) or IME-mangled artifacts (`kis` from `kiss`).
  var oovKeepBaseInvalidMarkedVi: Float = -8.25
  /// Stricter OOV null-hypothesis floor for ASCII tokens in code/terminal apps (protects identifiers & flags).
  var oovKeepBaseCode: Float = -3.75
  /// Extra OOV protection for very short ASCII tokens (<= 3 chars) where abbreviations are common.
  var shortOovKeepBoost: Float = 0.65
  /// Language continuity bonus when candidate matches the language of `prev1`.
  var languageContinuityBonus: Float = 0.30
  /// Extra English bias inside code editors & terminals.
  var codeAppEnglishBonus: Float = 0.40

  static let `default` = ContextGraphParameters()
}

/// Scored candidate entry for diagnostics & unit tests.
struct ScoredCandidate: Equatable, Sendable {
  let canonicalText: String
  let channel: LatticeChannel
  let keyLog10P: Float
  let lmLog10P: Float
  let lmOrder: Int
  let totalScore: Float
  let posterior: Float
}

/// Output decision from `ContextGraphDecoder`.
struct ContextGraphDecision: Equatable, Sendable {
  /// Final replacement string (tone-placement & case preserved), or `nil` if kept unchanged.
  let replacementText: String?
  /// Canonical lowercase winner string (`canonicalText`).
  let canonicalWinner: String?
  /// Calibrated posterior probability of the winner (`0.0 ... 1.0`).
  let confidence: Float
  /// Channel that generated the winning fix.
  let channel: LatticeChannel?
  /// Whether this was a real-word (Regime B) fix vs non-word/Eng-Vi (Regime A).
  let isRealWordFix: Bool
  /// Top scored candidates (for diagnostics & calibration).
  let topCandidates: [ScoredCandidate]
  /// Human-readable skip reason when `replacementText == nil`.
  let skipReason: String?
}

/// Personal Zero-Diary feedback loaded into RAM from SQLite.
struct PersonalGraphFeedback: Equatable, Sendable {
  /// Suppressed `(trigger|replacement)` pairs that the user explicitly undid via 1-Tap Backspace.
  var suppressedPairs: Set<String> = []
  /// Triggers undone >= 2 times — completely exempt from probabilistic auto-correction.
  var suppressedTriggers: Set<String> = []
  /// Single-token personal vocabulary (proper names, jargon) that get a strong `H_keep` boost.
  var personalWhitelist: Set<String> = []

  static let empty = PersonalGraphFeedback()

  static func pairKey(trigger: String, replacement: String) -> String {
    "\(CompactTrigramLM.canonicalize(trigger))|\(CompactTrigramLM.canonicalize(replacement))"
  }
}

/// Evaluates the 2-word context graph `(w_{t-2}, w_{t-1}) -> C(O_t)` on the RAM hot path.
final class ContextGraphDecoder: Sendable {
  private static let ln10: Float = 2.3025851

  private static let codeAppPrefixes: [String] = [
    "com.apple.dt.Xcode",
    "com.apple.Terminal",
    "com.googlecode.iterm2",
    "com.microsoft.VSCode",
    "com.todesktop.230313mzl4w4u92",  // Cursor
    "com.mitchellh.ghostty",
    "dev.warp.Warp-Stable",
    "net.kovidgoyal.kitty",
    "org.alacritty",
    "com.jetbrains.",
    "dev.zed.Zed",
    "com.sublimetext.",
    "com.panic.Nova",
    "com.barebones.bbedit",
    "com.tinyapp.TablePlus",
    "com.postmanlabs.mac",
    "com.insomnia.app",
    "com.github.atom",
  ]

  let lm: CompactTrigramLM
  let parameters: ContextGraphParameters

  init(lm: CompactTrigramLM, parameters: ContextGraphParameters = .default) {
    self.lm = lm
    self.parameters = parameters
  }

  /// Main entry point invoked at Space/punctuation when no explicit `SmartRule` matched.
  func decode(
    observation obs: WordObservation,
    context: GraphContext,
    mode: ContextGraphMode,
    feedback: PersonalGraphFeedback = .empty
  ) -> ContextGraphDecision {
    guard mode != .off else {
      return skipped("mode_off")
    }

    let word = obs.wordOutput
    let raw = obs.rawKeys
    let lowerWord = word.precomposedStringWithCanonicalMapping.lowercased()
    let canonicalWord = CompactTrigramLM.canonicalize(lowerWord)

    // 1. Fast Hard Safety Gates (O(1), before any lattice generation)
    if let gateFailure = checkSafetyGates(
      word: word,
      lowerWord: lowerWord,
      canonicalWord: canonicalWord,
      raw: raw,
      obs: obs,
      context: context,
      feedback: feedback
    ) {
      return skipped(gateFailure)
    }

    // 2. Generate Multi-Channel Keystroke Lattice (always contains H_keep at index 0)
    let candidates = KeystrokeLattice.generate(for: obs, lm: lm)
    guard candidates.count > 1 else {
      return skipped("no_alternatives")
    }

    // 3. Resolve 2-word left context IDs in O(log V)
    let isCodeApp = Self.isCodeOrTerminalApp(context.appBundleId)
    let (w0, w1, prev1Flags) = resolveContextIds(context)

    let keep = candidates[0]
    let keepIsValidVi = keep.flags.contains(.vietnamese)
    let keepIsValidEn = keep.flags.contains(.english)
    let keepIsKnown = keepIsValidVi || keepIsValidEn
    let keepIsPersonal = feedback.personalWhitelist.contains(canonicalWord)

    // 4. Score every candidate on the 3-node graph (w0 -> w1 -> c)
    var scored: [ScoredCandidate] = []
    scored.reserveCapacity(candidates.count)

    var maxScore = -Float.greatestFiniteMagnitude
    var keepLMScore: Float = lm.unkLog10P

    for cand in candidates {
      // Skip candidates explicitly suppressed by user's 1-Tap Undo
      if cand.channel != .keep {
        let key = PersonalGraphFeedback.pairKey(
          trigger: canonicalWord, replacement: cand.canonicalText)
        if feedback.suppressedPairs.contains(key) {
          continue
        }
        // In `.safe` mode (Regime A), only allow corrections when current word is invalid (non-word)
        // OR when doing Eng-Vi raw rescue on a valid short marked letter (`í → is`, `ò → of`, etc.)
        if mode == .safe && keepIsKnown && cand.channel != .engViRescue {
          continue
        }
        // In code/terminal apps, never do Vietnamese real-word substitution (too risky for code/CLI)
        if isCodeApp && keepIsKnown && cand.channel != .engViRescue {
          continue
        }
      }

      let lmResult: (log10P: Float, order: Int)
      if let id = cand.tokenId {
        lmResult = lm.queryDetail(w0: w0, w1: w1, w2: id)
      } else {
        lmResult = (lm.unkLog10P, 0)
      }

      var total: Float
      if cand.channel == .keep {
        keepLMScore = lmResult.log10P
        if keepIsKnown {
          total = parameters.lmWeight * lmResult.log10P
        } else {
          // Explicit OOV Keep Floor:
          // 1. Marked non-ASCII OOV (`khôgn`, `cũgn`, `đượcc`, `fĩ`, `wá`) or IME-altered raw artifact
          //    (`kis` from `kiss`, `ofer` from `offer`) has a tiny prior of being intentional.
          // 2. Pure-ASCII OOV with unmistakable mangled Telex/VNI phonotactics (`phuowngg`, `ddugns`,
          //    `ddagn`, `rtieenr`, `fgox`, `khogn6`) gets a low prior in natural-text apps.
          // 3. Plausible ASCII OOV (`kuber`, `zalo`, `caffee`, `shopee`, `myvar`) keeps the protective floor.
          let isPureASCII = canonicalWord.allSatisfy(\.isASCII)
          let wasAlteredByIME = raw.lowercased() != lowerWord
          if !isPureASCII || wasAlteredByIME {
            total = parameters.oovKeepBaseInvalidMarkedVi
          } else if !isCodeApp
            && Self.hasMangledIMEFingerprint(canonicalWord, method: obs.typingMethod)
          {
            total = parameters.oovKeepBaseMangledIME
          } else {
            var oovFloor = isCodeApp ? parameters.oovKeepBaseCode : parameters.oovKeepBaseNatural
            if canonicalWord.count <= 3 {
              oovFloor += parameters.shortOovKeepBoost
            }
            total = max(parameters.lmWeight * lmResult.log10P, oovFloor)
          }
        }
        if keepIsPersonal {
          total += 2.50
        }
      } else {
        total = parameters.keyWeight * cand.keyLog10P + parameters.lmWeight * lmResult.log10P
      }

      // Language continuity & app-domain bias
      if cand.channel == .engViRescue && !keepIsValidVi {
        total += parameters.engRescueCorpusCompensation
      }
      if cand.flags.contains(.english) && !cand.flags.contains(.vietnamese) {
        if prev1Flags.contains(.english) && !prev1Flags.contains(.vietnamese) {
          total += parameters.languageContinuityBonus
        }
        if isCodeApp {
          total += parameters.codeAppEnglishBonus
        }
      } else if cand.flags.contains(.vietnamese) && !cand.flags.contains(.english) {
        if prev1Flags.contains(.vietnamese) && !prev1Flags.contains(.english) {
          total += parameters.languageContinuityBonus
        }
      }

      if total > maxScore { maxScore = total }
      scored.append(
        ScoredCandidate(
          canonicalText: cand.canonicalText,
          channel: cand.channel,
          keyLog10P: cand.keyLog10P,
          lmLog10P: lmResult.log10P,
          lmOrder: lmResult.order,
          totalScore: total,
          posterior: 0.0
        )
      )
    }

    guard scored.count > 1 else {
      return skipped("all_alternatives_filtered")
    }

    // 5. Compute Temperature-Calibrated Softmax Posterior over ALL candidates (including H_keep)
    let invTemp = Self.ln10 / max(parameters.temperature, 0.1)
    var weights = [Float](repeating: 0, count: scored.count)
    var sumExp: Float = 0
    for i in scored.indices {
      let z = (scored[i].totalScore - maxScore) * invTemp
      let w = z > -40 ? expf(z) : 0
      weights[i] = w
      sumExp += w
    }
    guard sumExp > 0 else { return skipped("numeric_underflow") }

    for i in scored.indices {
      let s = scored[i]
      scored[i] = ScoredCandidate(
        canonicalText: s.canonicalText,
        channel: s.channel,
        keyLog10P: s.keyLog10P,
        lmLog10P: s.lmLog10P,
        lmOrder: s.lmOrder,
        totalScore: s.totalScore,
        posterior: weights[i] / sumExp
      )
    }

    scored.sort { $0.posterior > $1.posterior }
    let top = scored[0]
    let secondPosterior = scored.count > 1 ? scored[1].posterior : 0.0
    let topPreview = Array(scored.prefix(4))

    guard top.channel != .keep else {
      return ContextGraphDecision(
        replacementText: nil,
        canonicalWinner: top.canonicalText,
        confidence: top.posterior,
        channel: .keep,
        isRealWordFix: false,
        topCandidates: topPreview,
        skipReason: "keep_won"
      )
    }

    // 6. Regime Threshold & Margin Verification
    let isRealWordFix = keepIsKnown && top.channel != .engViRescue
    let requiredThreshold =
      isRealWordFix ? parameters.realWordThreshold : parameters.nonWordThreshold

    guard top.posterior >= requiredThreshold else {
      return ContextGraphDecision(
        replacementText: nil,
        canonicalWinner: top.canonicalText,
        confidence: top.posterior,
        channel: top.channel,
        isRealWordFix: isRealWordFix,
        topCandidates: topPreview,
        skipReason: "below_threshold"
      )
    }

    guard (top.posterior - secondPosterior) >= parameters.minMargin else {
      return ContextGraphDecision(
        replacementText: nil,
        canonicalWinner: top.canonicalText,
        confidence: top.posterior,
        channel: top.channel,
        isRealWordFix: isRealWordFix,
        topCandidates: topPreview,
        skipReason: "margin_too_small"
      )
    }

    if isRealWordFix {
      // Real-word fixes require real context (at least 1 preceding word) and strong LM surprise gap
      guard !context.atSentenceStart && w1 != CompactTrigramLM.unkId else {
        return ContextGraphDecision(
          replacementText: nil,
          canonicalWinner: top.canonicalText,
          confidence: top.posterior,
          channel: top.channel,
          isRealWordFix: true,
          topCandidates: topPreview,
          skipReason: "real_word_needs_context"
        )
      }
      let lmGain = top.lmLog10P - keepLMScore
      guard lmGain >= parameters.realWordMinLMGain else {
        return ContextGraphDecision(
          replacementText: nil,
          canonicalWinner: top.canonicalText,
          confidence: top.posterior,
          channel: top.channel,
          isRealWordFix: true,
          topCandidates: topPreview,
          skipReason: "real_word_lm_gain_low"
        )
      }
    }

    // 7. Format Output: apply user's tonePlacement style + preserve original casing
    let withToneStyle = CompactTrigramLM.applyTonePlacement(
      top.canonicalText,
      placement: obs.engineConfig.tonePlacement
    )
    let cased = SmartRuleEngine.preserveCase(of: word, onto: withToneStyle)

    return ContextGraphDecision(
      replacementText: cased,
      canonicalWinner: top.canonicalText,
      confidence: top.posterior,
      channel: top.channel,
      isRealWordFix: isRealWordFix,
      topCandidates: topPreview,
      skipReason: nil
    )
  }

  // MARK: - Helpers

  static func isCodeOrTerminalApp(_ bundleId: String) -> Bool {
    guard !bundleId.isEmpty else { return false }
    let lower = bundleId.lowercased()
    return codeAppPrefixes.contains { lower.hasPrefix($0.lowercased()) }
  }

  /// Detects objective Telex/VNI phonotactic impossibilities in an OOV pure-ASCII string
  /// (never matches plausible English words or brand names like `kuber`, `zalo`, `caffee`, `shopee`, `myvar`).
  static func hasMangledIMEFingerprint(_ word: String, method: TypingMethods) -> Bool {
    guard word.count >= 3 else { return false }

    if method == .vni {
      if word.contains(where: { "123456789".contains($0) }) { return true }
      if word.hasPrefix("dd") { return true }
    }

    // Unmistakable Telex internal markers (never appear in English/brand names like caffee/shopee/kuber/zalo)
    let telexSubstrings = [
      "uw", "ow", "aw", "dd", "uow", "aaj", "aas", "aaf", "aar", "aax",
      "eej", "ees", "eef", "eer", "eex", "ooj", "oos", "oof", "oor", "oox",
      "wng", "wnh", "woc", "wow", "ngg", "nng", "nhh", "nnh", "mgs", "tgs",
      "vgs", "ygs", "pngs", "sbg", "gnf", "gns", "gnr", "gnx", "gnj",
      "hnf", "hns", "hnr", "hnx", "hnj", "hcs", "hcj", "fgo", "cugn", "khogn", "dagn",
      "ddj", "mjoo", "nhxu", "ngfu", "qusy", "qufy", "quja", "nghje",
      "htoo", "htee", "htaa", "cahc", "sahc", "khahc", "thihc", "chihn", "tihn",
    ]
    for sub in telexSubstrings where word.contains(sub) {
      return true
    }

    // Impossible English/Latin word-initial consonant clusters caused by Telex rollover / transposition / bounce
    let mangledPrefixes = [
      "lf", "lj", "lx", "fg", "gn", "rt", "hc", "hk", "ht", "hp", "hn", "thf", "thj", "thx", "ths",
      "thr",
      "khf", "khj", "khx", "khs", "khr", "nhf", "nhj", "nhx", "nhs", "nhr",
      "phf", "phj", "phx", "phs", "phr", "chf", "chj", "chx", "chs", "chr",
      "trf", "trj", "trx", "trs", "trr", "ngf", "ngj", "ngx", "ngs", "ngr",
      "bs", "bf", "bj", "bx", "cs", "cf", "cj", "cx", "ds", "df", "dj", "dx",
      "gs", "gf", "gj", "gx", "hs", "hf", "hj", "hx", "ks", "kf", "kj", "kx",
      "ms", "mf", "mj", "mx", "ns", "nf", "nj", "nx", "ps", "pf", "pj", "px",
      "qs", "qf", "qj", "qx", "rs", "rf", "rj", "rx", "ts", "tf", "tj", "tx",
      "vs", "vf", "vj", "vx", "xs", "xf", "xj", "kk", "pp", "tt", "nn", "mm",
      "bb", "cc", "gg", "vv", "cd", "dc", "cg", "gc",
    ]
    for pre in mangledPrefixes where word.hasPrefix(pre) {
      return true
    }

    // Impossible English/Latin word-final clusters caused by coda transposition / tone rollover / adjacent typo
    let mangledSuffixes = [
      "gn", "hn", "bg", "bgs", "bgf", "bgr", "bgx", "bgj",
      "nj", "jn", "cj", "tj", "pj", "mj", "gj", "gf", "gx", "nf", "nx", "nr",
      "mf", "mx", "mr", "cf", "cx", "tf", "tx", "pf", "px",
      "wf", "ws", "wr", "wx", "wj", "ox", "oj", "ax", "aj", "ex", "ej", "ix", "ij", "ux", "uj",
      "nn", "gg", "hh", "mm", "pp", "cc", "vv", "bb", "dd",
    ]
    for suf in mangledSuffixes where word.hasSuffix(suf) {
      // Allow legitimate English words ending in -nn/-gg/-mm/-pp/-dd/-ss (already in LM vocab,
      // and guard 3-letter words like `ann`, `egg`, `add`, `odd`)
      if suf.count == 2 && suf.first == suf.last && word.count <= 4 {
        continue
      }
      return true
    }

    return false
  }

  private func resolveContextIds(_ context: GraphContext) -> (
    w0: UInt16, w1: UInt16, prev1Flags: VocabFlags
  ) {
    if context.atSentenceStart {
      return (CompactTrigramLM.bosId, CompactTrigramLM.bosId, [])
    }
    guard let p1 = context.prev1, !p1.isEmpty, let id1 = lm.tokenId(for: p1) else {
      return (CompactTrigramLM.unkId, CompactTrigramLM.unkId, [])
    }
    let flags1 = lm.flags(for: id1)
    if let p2 = context.prev2, !p2.isEmpty {
      if let id0 = lm.tokenId(for: p2) {
        return (id0, id1, flags1)
      }
      return (CompactTrigramLM.unkId, id1, flags1)
    }
    // Single word after sentence start -> (<BOS>, w1)
    return (CompactTrigramLM.bosId, id1, flags1)
  }

  private func checkSafetyGates(
    word: String,
    lowerWord: String,
    canonicalWord: String,
    raw: String,
    obs: WordObservation,
    context: GraphContext,
    feedback: PersonalGraphFeedback
  ) -> String? {
    guard !word.isEmpty, word.count <= 16 else { return "length_out_of_range" }

    // 1-letter words are ONLY eligible if marked Vietnamese with multi-char English raw (`í` from `is`, `ò` from `of`, etc.)
    if word.count == 1 {
      let isMarkedSingle =
        word.allSatisfy(\.isLetter) && word != TypoClassifier.stripDiacritics(word)
      let hasMultiCharRaw = raw.count >= 2 && raw.allSatisfy({ $0.isASCII && $0.isLetter })
      guard isMarkedSingle && hasMultiCharRaw else { return "single_char" }
    } else {
      // Check character validity (allow VNI mark digits 1-9 inside recovery tokens like `l2a`, `kh6ong`)
      if obs.typingMethod == .vni {
        guard word.first?.isLetter == true else { return "starts_non_letter" }
        var digitCount = 0
        for ch in word {
          if ch.isLetter { continue }
          if "123456789".contains(ch) {
            digitCount += 1
          } else {
            return "non_letter_symbol"
          }
        }
        if digitCount > 2 { return "too_many_digits" }
      } else {
        guard word.allSatisfy(\.isLetter) else { return "non_letter_symbol" }
      }
    }

    // Reject ALLCAPS acronyms (`API`, `SQL`, `CTC`, `HCM`)
    if word.count >= 2 && word == word.uppercased() && word != word.lowercased() {
      return "all_caps"
    }

    // Reject internal mixed-case identifiers (`wordBuffer`, `iPhone`, `useState`)
    if word.count >= 2 && word != lowerWord {
      let tail = word.dropFirst()
      if !(word.first?.isUppercase == true && String(tail) == String(tail).lowercased()) {
        return "mixed_case"
      }
    }

    // Reject mid-sentence capitalized Proper Nouns (`Khánh`, `Caffee`, `Zalo`, `Hưng`, `Kuber`),
    // while still rescuing unambiguously mangled Vietnamese syllables (`Khôgn`, `Đượcc`) and
    // Telex early-tone rollovers (`Lfa`, `Thfi`).
    if PrivacyGate.isMidSentenceProperNoun(word, atSentenceStart: context.atSentenceStart) {
      let hasVietnameseMark = !canonicalWord.allSatisfy(\.isASCII)
      let isKnownToken = lm.isVietnamese(canonicalWord) || lm.isEnglish(canonicalWord)
      let isUnambiguousMarkedTypo = hasVietnameseMark && !isKnownToken
      let isTelexRollover =
        obs.typingMethod == .telex
        && !isKnownToken
        && TypoClassifier.resolveTelexEarlyTone(word, config: obs.engineConfig) != nil
      if !isUnambiguousMarkedTypo && !isTelexRollover {
        return "proper_noun"
      }
    }

    // Reject protected chat abbreviations & tech acronyms (`ko`, `dc`, `ok`, `fb`, `pr`, `api`, `k8s`...)
    if lm.isProtectedAbbrev(canonicalWord) {
      return "protected_abbrev"
    }

    // Reject words the user has repeatedly undone or whitelisted
    if feedback.suppressedTriggers.contains(canonicalWord) {
      return "user_suppressed_trigger"
    }

    return nil
  }

  private func skipped(_ reason: String) -> ContextGraphDecision {
    ContextGraphDecision(
      replacementText: nil,
      canonicalWinner: nil,
      confidence: 0,
      channel: nil,
      isRealWordFix: false,
      topCandidates: [],
      skipReason: reason
    )
  }
}
