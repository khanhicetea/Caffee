//
//  TypoClassifierAndPrivacy.swift
//  Caffee
//

import Foundation

/// Staggered 2D QWERTY layout geometry for detecting adjacent fat-finger slips.
enum KeyboardGeometry {
  struct Point {
    let x: Double
    let y: Double
  }

  private static let coordinates: [Character: Point] = {
    let rows: [(y: Double, offset: Double, keys: String)] = [
      (0, 0.00, "qwertyuiop"),
      (1, 0.35, "asdfghjkl"),
      (2, 0.85, "zxcvbnm"),
    ]
    var map: [Character: Point] = [:]
    for row in rows {
      for (index, ch) in row.keys.enumerated() {
        map[ch] = Point(x: Double(index) + row.offset, y: row.y)
      }
    }
    return map
  }()

  static func distance(_ a: Character, _ b: Character) -> Double {
    guard let la = String(a).lowercased().first,
      let lb = String(b).lowercased().first,
      let pa = coordinates[la],
      let pb = coordinates[lb]
    else { return .infinity }
    return hypot(pa.x - pb.x, pa.y - pb.y)
  }

  static func isAdjacent(_ a: Character, _ b: Character) -> Bool {
    distance(a, b) <= 1.45
  }
}

/// Deterministic zero-diary privacy filter. Runs in RAM before anything touches SQLite.
enum PrivacyGate {
  static let builtInExcludedAppPrefixes: [String] = [
    "com.1password",
    "com.agilebits.onepassword",
    "com.bitwarden",
    "com.apple.keychainaccess",
    "com.lastpass",
    "com.dashlane",
    "org.keepassxc",
    "com.apple.Passwords",
  ]

  static func isExcludedApp(_ bundleId: String, userExcluded: Set<String>) -> Bool {
    if userExcluded.contains(bundleId) { return true }
    let lower = bundleId.lowercased()
    return builtInExcludedAppPrefixes.contains { lower.hasPrefix($0.lowercased()) }
  }

  /// Accepts only natural alphabetic words (2...20 letters, or 1 letter with a Vietnamese mark
  /// when explicitly allowed for `wrongOutput` like `í`, `á`, `ô`). Rejects digits, emails, URLs,
  /// symbols, and camelCase/internal-mixed-case secrets like `apiKey` or `skAbc`.
  static func isSafeWordToken(_ token: String, allowSingleMarkedLetter: Bool = false) -> Bool {
    if allowSingleMarkedLetter, token.count == 1, token.allSatisfy(\.isLetter),
      token != TypoClassifier.stripDiacritics(token)
    {
      return true
    }
    guard (2...20).contains(token.count) else { return false }
    guard token.allSatisfy(\.isLetter) else { return false }

    let lower = token.lowercased()
    let upper = token.uppercased()
    if token == lower || token == upper {
      return true
    }

    // Allow simple TitleCase ("Caffee", "Tiếng") only; reject internal uppercase ("myToken").
    let tail = token.dropFirst()
    return token.first?.isUppercase == true && String(tail) == String(tail).lowercased()
  }

  static func isMidSentenceProperNoun(_ word: String, atSentenceStart: Bool) -> Bool {
    guard !atSentenceStart, word.count >= 2 else { return false }
    guard let first = word.first, first.isUppercase else { return false }
    let tail = String(word.dropFirst())
    return tail == tail.lowercased() && tail != tail.uppercased()
  }

  static func sanitizeContextWord(_ prevWord: String?, isPrevStartOfSentence: Bool = false)
    -> String?
  {
    guard let prevWord, (2...15).contains(prevWord.count) else { return nil }
    guard isSafeWordToken(prevWord) else { return nil }
    guard !isMidSentenceProperNoun(prevWord, atSentenceStart: isPrevStartOfSentence) else {
      return nil
    }
    return prevWord.lowercased()
  }
}

/// Classifies correction events into actionable typo / Eng-Vi categories and enforces Selective Bigram.
enum TypoClassifier {
  private static let toneOrHornKeys: Set<Character> = Set("sfrxjw1234578")
  private static let allMarkKeys: Set<Character> = Set("sfrxjwaeod123456789")

  static func stripDiacritics(_ text: String) -> String {
    let folded = text.folding(
      options: [.diacriticInsensitive, .caseInsensitive],
      locale: Locale(identifier: "vi_VN")
    )
    return folded.replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "d")
  }

  /// Optimal String Alignment (restricted Damerau-Levenshtein) distance.
  static func damerauLevenshtein(_ lhs: String, _ rhs: String) -> Int {
    let a = Array(lhs)
    let b = Array(rhs)
    let m = a.count
    let n = b.count
    if m == 0 { return n }
    if n == 0 { return m }

    var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
    for i in 0...m { dp[i][0] = i }
    for j in 0...n { dp[0][j] = j }

    for i in 1...m {
      for j in 1...n {
        let cost = a[i - 1] == b[j - 1] ? 0 : 1
        var best = min(
          dp[i - 1][j] + 1,
          dp[i][j - 1] + 1,
          dp[i - 1][j - 1] + cost
        )
        if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
          best = min(best, dp[i - 2][j - 2] + 1)
        }
        dp[i][j] = best
      }
    }
    return dp[m][n]
  }

  /// True when `word` is a plausible Vietnamese syllable (or Eng-Vi clash), so context is helpful.
  static func isAmbiguousWord(_ word: String, config: EngineConfig) -> Bool {
    let stripped = stripDiacritics(word)
    guard !stripped.isEmpty else { return false }
    let parsed = TiengVietParser.parse(Array(stripped), config: config)
    return !parsed.nguyenAm.isEmpty && !TiengVietValidator.needsRecovery(parsed)
  }

  /// Replays raw ASCII keystrokes through the active typing method and returns the marked
  /// Vietnamese syllable if it forms a valid syllable with diacritics.
  static func replayAsVietnamese(
    _ raw: String,
    method: TypingMethods,
    config: EngineConfig
  ) -> String? {
    guard !raw.isEmpty else { return nil }
    var buffer = WordBuffer()
    buffer.config = config
    let engine: TypingMethod = method == .telex ? Telex() : VNI()
    for ch in raw {
      buffer.push(char: ch, engine: engine)
    }
    guard !buffer.stopProcessing,
      !buffer.wordState.needsRecovery,
      !buffer.wordState.thanhPhanTieng.nguyenAm.isEmpty,
      buffer.transformed != raw,
      buffer.transformed.lowercased() != stripDiacritics(buffer.transformed)
    else { return nil }
    return buffer.transformed
  }

  private static let sBlockedOnsetsForEarlyTone: Set<String> = ["c", "p", "t", "s", "k", "x"]
  private static let earlyToneVowels: Set<Character> = Set("aeiouy")

  /// Rescues Telex early-tone rollover where a tone key is pressed right before the vowel
  /// (e.g. `lfa` → `là`, `thfi` → `thì`, `ngfay` → `ngày`).
  static func resolveTelexEarlyTone(_ word: String, config: EngineConfig) -> String? {
    guard (3...10).contains(word.count),
      word.allSatisfy({ $0.isASCII && $0.isLetter })
    else { return nil }
    if word == word.uppercased() { return nil }

    let lower = word.lowercased()
    guard let onset = TiengViet.phuAmDauTrie(allowForeign: false).findLongestPrefix(in: lower),
      !onset.isEmpty
    else { return nil }

    let rest = lower.dropFirst(onset.count)
    guard rest.count >= 2, let candidateTone = rest.first else { return nil }
    let afterTone = String(rest.dropFirst())
    guard let firstAfterTone = afterTone.first, earlyToneVowels.contains(firstAfterTone) else {
      return nil
    }

    let isAllowedTone: Bool
    switch candidateTone {
    case "f", "j", "x":
      isAllowedTone = true
    case "s":
      isAllowedTone = !sBlockedOnsetsForEarlyTone.contains(onset)
    default:
      isAllowedTone = false
    }
    guard isAllowedTone else { return nil }

    let reordered = onset + afterTone + String(candidateTone)
    guard let resolved = replayAsVietnamese(reordered, method: .telex, config: config) else {
      return nil
    }
    return SmartRuleEngine.preserveCase(of: word, onto: resolved)
  }

  static func classify(
    _ event: CorrectionEvent,
    excludedApps: Set<String>,
    engineConfig: EngineConfig = EngineConfig(),
    typingMethod: TypingMethods = .telex
  ) -> ClassifiedCorrection? {
    guard !PrivacyGate.isExcludedApp(event.appBundleId, userExcluded: excludedApps) else {
      return nil
    }
    guard PrivacyGate.isSafeWordToken(event.wrongOutput, allowSingleMarkedLetter: true),
      PrivacyGate.isSafeWordToken(event.rightOutput),
      PrivacyGate.isSafeWordToken(event.wrongRaw)
    else {
      return nil
    }

    let wOut = event.wrongOutput.lowercased()
    let rOut = event.rightOutput.lowercased()
    let wRaw = event.wrongRaw.lowercased()
    let rRaw = event.rightRaw.lowercased()

    guard wOut != rOut else { return nil }

    if PrivacyGate.isMidSentenceProperNoun(
      event.wrongOutput, atSentenceStart: event.isWordStartOfSentence)
      && PrivacyGate.isMidSentenceProperNoun(
        event.rightOutput, atSentenceStart: event.isWordStartOfSentence)
    {
      return nil
    }

    let wStripped = stripDiacritics(wOut)
    let rStripped = stripDiacritics(rOut)

    let classification: (category: CorrectionCategory, triggerRaw: String?, confidence: Double)?

    if event.gesture == .doubleKeyCancel,
      wOut != wStripped,
      rOut == wRaw
    {
      classification = (.engViCancel, wRaw, 0.95)
    } else if wOut != wStripped, rOut == rStripped, rOut == wRaw {
      classification = (.engViCancel, wRaw, 0.92)
    } else if isOverTapCancel(wRaw: wRaw, rRaw: rRaw) {
      classification = (.overTapCancel, nil, 0.90)
    } else if isAdjacentFatFinger(wRaw: wRaw, rRaw: rRaw) {
      classification = (.adjacentKey, nil, 0.95)
    } else if let swapped = singleAdjacentSwap(wRaw, rRaw),
      toneOrHornKeys.contains(swapped.0) || toneOrHornKeys.contains(swapped.1)
    {
      classification = (.telexOrder, nil, 0.94)
    } else if singleAdjacentSwap(wRaw, rRaw) != nil
      || singleAdjacentSwap(wStripped, rStripped) != nil
    {
      classification = (.transposition, nil, 0.94)
    } else {
      let dist = min(damerauLevenshtein(wRaw, rRaw), damerauLevenshtein(wOut, rOut))
      let maxLen = max(wOut.count, rOut.count)
      let ratio = Double(maxLen - dist) / Double(max(1, maxLen))
      if (maxLen <= 4 && dist == 1) || (maxLen >= 5 && dist <= 2 && ratio >= 0.60) {
        classification = (.similarTypo, nil, 0.85)
      } else {
        classification = nil
      }
    }

    guard let result = classification else { return nil }

    var finalReplacement = rOut
    if !result.category.isEngVi,
      rOut == rStripped,
      rRaw == rOut,
      !isAmbiguousWord(rOut, config: engineConfig),
      let intended = replayAsVietnamese(rOut, method: typingMethod, config: engineConfig)
    {
      finalReplacement = intended.lowercased()
    }

    // Selective Bigram: attach `previousWord` only for Eng-Vi conflicts or valid-looking syllables.
    let needsContext = result.category.isEngVi || isAmbiguousWord(wOut, config: engineConfig)
    let contextPrev = needsContext ? PrivacyGate.sanitizeContextWord(event.previousWord) : nil

    return ClassifiedCorrection(
      triggerOutput: wOut,
      triggerRaw: result.triggerRaw,
      replacement: finalReplacement,
      category: result.category,
      appBundleId: event.appBundleId,
      previousWord: contextPrev,
      confidence: result.confidence
    )
  }

  // MARK: - Private classification helpers

  private static func isOverTapCancel(wRaw: String, rRaw: String) -> Bool {
    let wChars = Array(wRaw)
    let rChars = Array(rRaw)
    guard wChars.count == rChars.count + 1 else { return false }
    for idx in wChars.indices where allMarkKeys.contains(wChars[idx]) {
      let hasAdjacentDuplicate =
        (idx > 0 && wChars[idx - 1] == wChars[idx])
        || (idx + 1 < wChars.count && wChars[idx + 1] == wChars[idx])
      guard hasAdjacentDuplicate else { continue }
      var candidate = wChars
      candidate.remove(at: idx)
      if candidate == rChars { return true }
    }
    return false
  }

  private static func isAdjacentFatFinger(wRaw: String, rRaw: String) -> Bool {
    let wChars = Array(wRaw)
    let rChars = Array(rRaw)

    // Case 1: Extra 1 character inserted adjacent to one of its neighbors (e.g. fgox -> gox).
    if wChars.count == rChars.count + 1 {
      for idx in wChars.indices {
        var candidate = wChars
        let extra = candidate.remove(at: idx)
        guard candidate == rChars else { continue }
        let leftMatch = idx > 0 && KeyboardGeometry.isAdjacent(extra, wChars[idx - 1])
        let rightMatch = idx < candidate.count && KeyboardGeometry.isAdjacent(extra, candidate[idx])
        if leftMatch || rightMatch { return true }
      }
    }

    // Case 2: Same length, 1 character substituted by an adjacent key (e.g. chubg -> chung).
    if wChars.count == rChars.count {
      var diffIndices: [Int] = []
      for i in wChars.indices where wChars[i] != rChars[i] {
        diffIndices.append(i)
      }
      if diffIndices.count == 1, let idx = diffIndices.first {
        return KeyboardGeometry.isAdjacent(wChars[idx], rChars[idx])
      }
    }

    return false
  }

  private static func singleAdjacentSwap(_ lhs: String, _ rhs: String) -> (Character, Character)? {
    let a = Array(lhs)
    let b = Array(rhs)
    guard a.count == b.count, a.count >= 2 else { return nil }

    var diffs: [Int] = []
    for i in a.indices where a[i] != b[i] {
      diffs.append(i)
    }
    guard diffs.count == 2, diffs[1] == diffs[0] + 1 else { return nil }
    let i = diffs[0]
    let j = diffs[1]
    if a[i] == b[j] && a[j] == b[i] {
      return (a[i], a[j])
    }
    return nil
  }
}
