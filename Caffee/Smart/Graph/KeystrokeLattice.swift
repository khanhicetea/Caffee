//
//  KeystrokeLattice.swift
//  Caffee
//
//  Multi-channel keystroke error lattice generator (Channels C0–C6) producing
//  candidate hypotheses and emission log10 probabilities P_key(O_t | c).
//

import Foundation

/// Which error channel generated a candidate hypothesis.
enum LatticeChannel: String, Sendable, Equatable {
  /// Original typed word (null hypothesis H_keep).
  case keep
  /// CTC-style duplicate/bounce collapse (`củaa → của`, `đượcc → được`, `tieenss → tiến`).
  case repeatCollapse
  /// Telex/VNI early/late mark key rollover (`lfa → là`, `crua → của`, `mjoot → một`, `kh6ong → không`).
  case markReorder
  /// Adjacent transposition (`khôgn → không`, `cũgn → cũng`, `đagn → đang`, `alf → là`).
  case transposition
  /// Fat-finger extra adjacent key (`fgox → gõ`).
  case fatFingerInsert
  /// Missing single letter (`khôg → không`, `đag → đang`, `trog → trong`).
  case missingKey
  /// QWERTY adjacent key substitution (`chubg → chung`, `khôbg → không`).
  case adjacentSub
  /// Single tone/diacritic/đ slip (`hộc → học`, `cò → có`, `đươc → được`, `tối → tôi`).
  case diacriticSlip
  /// Bilingual Eng-Vi raw restoration (`fĩ → fix`, `wá → was`, `í → is`).
  case engViRescue
}

/// One candidate hypothesis in the word decoding lattice.
struct LatticeCandidate: Equatable, Sendable {
  /// Canonical lowercase NFC form (used for LM lookup).
  let canonicalText: String
  /// Vocabulary ID in `CompactTrigramLM` (`nil` only for OOV `keep` hypothesis).
  let tokenId: UInt16?
  /// Token flags from `CompactTrigramLM`.
  let flags: VocabFlags
  /// Primary error channel that produced this candidate with the highest emission probability.
  let channel: LatticeChannel
  /// Emission log10 probability `log10 P_key(O_t | c)` (0.0 for keep, negative for edits).
  let keyLog10P: Float
}

/// Observation captured at word boundary (Space / punctuation) for lattice decoding.
struct WordObservation: Sendable {
  let wordOutput: String
  let rawKeys: String
  /// Inter-key intervals in milliseconds matching `rawKeys` indices (`deltas[0] = 0`).
  let interKeyDeltasMs: [UInt16]
  let typingMethod: TypingMethods
  let engineConfig: EngineConfig
  let isQwertyLayout: Bool

  init(
    wordOutput: String,
    rawKeys: String,
    interKeyDeltasMs: [UInt16] = [],
    typingMethod: TypingMethods = .telex,
    engineConfig: EngineConfig = EngineConfig(),
    isQwertyLayout: Bool = true
  ) {
    self.wordOutput = wordOutput
    self.rawKeys = rawKeys
    self.interKeyDeltasMs = interKeyDeltasMs
    self.typingMethod = typingMethod
    self.engineConfig = engineConfig
    self.isQwertyLayout = isQwertyLayout
  }
}

/// Generates a bounded, phonologically filtered candidate lattice from `(rawKeys, wordOutput)`.
enum KeystrokeLattice {

  // MARK: - Emission Log10 Priors (Calibrated Base Values)

  private static let logPRepeatCollapse: Float = -0.75
  private static let logPRepeatBounceBonus: Float = 0.25  // Δt < 80ms
  private static let logPMarkReorder: Float = -0.80
  private static let logPMarkRolloverBonus: Float = 0.25  // Δt < 70ms
  private static let logPUnconsumedTelexW: Float = -0.60  // `bàwng → bằng`, `đạwt → đặt`, `đown → đơn`
  private static let logPTransposition: Float = -0.70
  private static let logPTranspositionRolloverBonus: Float = 0.25  // Δt < 70ms
  private static let logPFatFingerExtra: Float = -1.55
  private static let logPMissingKeyCommon: Float = -1.15  // e.g. dropped n before g, h in digraph
  private static let logPMissingKeyGeneral: Float = -1.75
  private static let logPAdjacentSubBase: Float = -1.60
  private static let logPDiacriticInvalidStopCoda: Float = -0.75  // đươc → được, viêt → việt
  private static let logPDiacriticSingleMark: Float = -1.75  // hộc → học, tối → tôi, ròi → rồi
  private static let logPDiacriticAdjacentTone: Float = -1.45  // r↔f, s↔x, etc.
  private static let logPEngViRescueInvalidVi: Float = 0.00  // fĩ → fix, wá → was, kis → kiss (exact raw match!)
  private static let logPEngViRescueAmbiguousVi: Float = -1.05  // í → is, ò → of, ứa → was

  private static let telexToneKeys: Set<Character> = Set("sfrxj")
  private static let telexMarkKeys: Set<Character> = Set("sfrxjw")
  private static let vniMarkKeys: Set<Character> = Set("123456789")

  /// Letters commonly dropped mid-word or in Vietnamese codas/digraphs (for C4b missing-key rescue).
  private static let insertionAlphabet: [Character] = Array("nhgctmpiuaeoơưôêâă")

  /// Precomputed QWERTY neighbors (distance <= 1.45) with exact 2D distances.
  private static let qwertyNeighbors: [Character: [(char: Character, dist: Double)]] = {
    let keys = Array("qwertyuiopasdfghjklzxcvbnm")
    var map: [Character: [(Character, Double)]] = [:]
    for a in keys {
      var list: [(Character, Double)] = []
      for b in keys where a != b {
        let d = KeyboardGeometry.distance(a, b)
        if d <= 1.45 {
          list.append((b, d))
        }
      }
      list.sort { $0.1 < $1.1 }
      map[a] = list
    }
    return map
  }()

  // MARK: - Main Entry Point

  /// Builds the deduplicated candidate lattice (always containing `.keep` as candidate 0).
  static func generate(
    for obs: WordObservation,
    lm: CompactTrigramLM
  ) -> [LatticeCandidate] {
    let lowerOutput = obs.wordOutput.precomposedStringWithCanonicalMapping.lowercased()
    let canonicalOutput = CompactTrigramLM.canonicalize(lowerOutput)
    let lowerRaw = obs.rawKeys.precomposedStringWithCanonicalMapping.lowercased()

    guard !canonicalOutput.isEmpty else { return [] }

    let keepId = lm.tokenId(for: canonicalOutput)
    let keepFlags: VocabFlags = keepId.map { lm.flags(for: $0) } ?? []
    let outputIsValidVi = keepFlags.contains(.vietnamese)
    let outputIsKnownWord = outputIsValidVi || keepFlags.contains(.english)

    // Map canonicalText -> best candidate (highest keyLog10P wins)
    var bestByText: [String: LatticeCandidate] = [:]
    bestByText.reserveCapacity(24)

    let keepCandidate = LatticeCandidate(
      canonicalText: canonicalOutput,
      tokenId: keepId,
      flags: keepFlags,
      channel: .keep,
      keyLog10P: 0.0
    )
    bestByText[canonicalOutput] = keepCandidate

    func propose(
      _ rawCandidate: String,
      channel: LatticeChannel,
      keyLog10P: Float,
      requireVietnamese: Bool = true
    ) {
      let canon = CompactTrigramLM.canonicalize(rawCandidate)
      guard canon != canonicalOutput, !canon.isEmpty else { return }
      guard let id = lm.tokenId(for: canon) else { return }
      let flags = lm.flags(for: id)
      if requireVietnamese && !flags.contains(.vietnamese) { return }

      if let existing = bestByText[canon] {
        if keyLog10P > existing.keyLog10P {
          bestByText[canon] = LatticeCandidate(
            canonicalText: canon,
            tokenId: id,
            flags: flags,
            channel: channel,
            keyLog10P: keyLog10P
          )
        }
      } else {
        bestByText[canon] = LatticeCandidate(
          canonicalText: canon,
          tokenId: id,
          flags: flags,
          channel: channel,
          keyLog10P: keyLog10P
        )
      }
    }

    let outputChars = Array(canonicalOutput)
    let rawChars = Array(lowerRaw)
    let engine: TypingMethod = obs.typingMethod == .telex ? Telex() : VNI()

    // C6: Eng-Vi Raw Rescue (check early — cheapest and highest precision!)
    if lowerRaw != lowerOutput, lowerRaw.count >= 2,
      lowerRaw.allSatisfy({ $0.isASCII && $0.isLetter })
    {
      if let rawId = lm.tokenId(for: lowerRaw) {
        let rawFlags = lm.flags(for: rawId)
        if rawFlags.contains(.english) || rawFlags.contains(.protectedAbbrev) {
          let lp = outputIsValidVi ? logPEngViRescueAmbiguousVi : logPEngViRescueInvalidVi
          propose(lowerRaw, channel: .engViRescue, keyLog10P: lp, requireVietnamese: false)
        }
      }
    }

    // C1: CTC Repeat-Collapse / Key Bounce
    if outputChars.count >= 3 {
      // 1a. Collapse duplicate adjacent characters in output (`củaa → của`, `đượcc → được`, `viếtt → viết`)
      for i in 0..<(outputChars.count - 1) where outputChars[i] == outputChars[i + 1] {
        var collapsed = outputChars
        collapsed.remove(at: i + 1)
        let candidate = String(collapsed)
        var lp = logPRepeatCollapse
        if i + 1 < obs.interKeyDeltasMs.count, obs.interKeyDeltasMs[i + 1] < 80 {
          lp += logPRepeatBounceBonus
        }
        propose(candidate, channel: .repeatCollapse, keyLog10P: lp)
      }

      // 1a-vni: VNI accidental Telex-style leading `dd` (`ddang → đang`, `ddược → được`, `ddến → đến`)
      if obs.typingMethod == .vni, !outputIsKnownWord, outputChars[0] == "d", outputChars[1] == "d"
      {
        let candidate = "đ" + String(outputChars.dropFirst(2))
        propose(candidate, channel: .repeatCollapse, keyLog10P: logPRepeatCollapse)
      }
    }

    // 1b. Collapse duplicate adjacent keys in rawKeys ONLY for invalid non-words (`tieenss → tiến`, `cungxx → cũng`, `toooi → tôi`).
    // Never treat intentional Telex circumflex doubles (`hoocj → hộc`, `toois → tối`) in valid words as cheap bounces.
    if !outputIsKnownWord, rawChars.count >= 3 {
      for i in 0..<(rawChars.count - 1) where rawChars[i] == rawChars[i + 1] {
        var collapsed = rawChars
        collapsed.remove(at: i + 1)
        let replayed = replay(collapsed, engine: engine, config: obs.engineConfig)
        if let replayed {
          var lp = logPRepeatCollapse - 0.10
          if i + 1 < obs.interKeyDeltasMs.count, obs.interKeyDeltasMs[i + 1] < 80 {
            lp += logPRepeatBounceBonus
          }
          propose(replayed, channel: .repeatCollapse, keyLog10P: lp)
        }
      }
    }

    // C2a: Unconsumed literal `w` inside a marked/ASCII Telex non-word (`bàwng → bằng`, `đạwt → đặt`, `đown → đơn`, `đuwa → đưa`)
    if obs.typingMethod == .telex, !outputIsKnownWord, outputChars.contains("w"),
      outputChars.count >= 3
    {
      var withoutW = outputChars
      if let wIdx = withoutW.firstIndex(of: "w") {
        withoutW.remove(at: wIdx)
        let stripped = TypoClassifier.stripDiacritics(String(withoutW))
        let baseChars = Array(stripped)
        let parsed = TiengVietParser.parse(baseChars, config: obs.engineConfig)
        if parsed.nucleus != .none, parsed.conLai.isEmpty {
          let (curTone, _, curGachD) = extractMarks(from: String(withoutW))
          let targetMus: [DauMu] =
            parsed.nucleus.containsA && !parsed.nucleus.containsU && !parsed.nucleus.containsO
            ? [.muNgua] : [.muMoc, .muNgua]
          for mu in targetMus {
            let rendered = TiengVietTransformer.transform(
              thanhPhanTieng: parsed,
              dauThanh: curTone,
              dauMu: mu,
              gachD: curGachD,
              mocCaHai: parsed.chuaNguyenAmUO && mu == .muMoc,
              tonePlacement: .firstVowel
            )
            propose(rendered, channel: .markReorder, keyLog10P: logPUnconsumedTelexW)
          }
        }
      }
    }

    // C2: Telex / VNI Mark-Order Rollover (`lfa → là`, `crua → của`, `mjoot → một`, `ddjuowc → được`, `kh6ong → không`)
    if !outputIsKnownWord, rawChars.count >= 3, rawChars.count <= 11 {
      let markSet = obs.typingMethod == .telex ? telexMarkKeys : vniMarkKeys
      let telexToneCount =
        obs.typingMethod == .telex ? rawChars.filter { telexToneKeys.contains($0) }.count : 0

      for i in 1..<(rawChars.count - 1) where markSet.contains(rawChars[i]) {
        // Avoid moving a tone key to the end if another tone key already exists (prevents `fgox → goxf → gò`)
        if obs.typingMethod == .telex && telexToneKeys.contains(rawChars[i]) && telexToneCount > 1 {
          continue
        }
        // Strategy A: move mark key to end of syllable (handles `lfa`, `thfi`, `crua`, `csac`, `mjoot`, `nhxuwng`, `ddjuowc`, `ngfuwowi`, `kh6ong`)
        var movedEnd = rawChars
        let mark = movedEnd.remove(at: i)
        movedEnd.append(mark)
        if let replayed = replay(movedEnd, engine: engine, config: obs.engineConfig) {
          var lp = logPMarkReorder
          if i + 1 < obs.interKeyDeltasMs.count, obs.interKeyDeltasMs[i + 1] < 70 {
            lp += logPMarkRolloverBonus
          }
          propose(replayed, channel: .markReorder, keyLog10P: lp)
        }

        // Strategy B: shift mark key right by 1 or 2 positions (handles early circumflex/horn before coda)
        for shift in 1...2 {
          let targetIdx = i + shift
          if targetIdx < rawChars.count - 1 {
            var shifted = rawChars
            let ch = shifted.remove(at: i)
            shifted.insert(ch, at: targetIdx)
            if let replayed = replay(shifted, engine: engine, config: obs.engineConfig) {
              var lp = logPMarkReorder - 0.08
              if i + 1 < obs.interKeyDeltasMs.count, obs.interKeyDeltasMs[i + 1] < 70 {
                lp += logPMarkRolloverBonus
              }
              propose(replayed, channel: .markReorder, keyLog10P: lp)
            }
          }
        }
      }
    }

    // C3: Adjacent Transposition (`khôgn → không`, `cũgn → cũng`, `đagn → đang`, `alf → là`)
    if outputChars.count >= 2, outputChars.count <= 9 {
      for i in 0..<(outputChars.count - 1) where outputChars[i] != outputChars[i + 1] {
        var swapped = outputChars
        swapped.swapAt(i, i + 1)
        var lp = logPTransposition
        if i + 1 < obs.interKeyDeltasMs.count, obs.interKeyDeltasMs[i + 1] < 70 {
          lp += logPTranspositionRolloverBonus
        }
        propose(String(swapped), channel: .transposition, keyLog10P: lp)
      }
    }

    if rawChars.count >= 2, rawChars.count <= 11 {
      for i in 0..<(rawChars.count - 1) where rawChars[i] != rawChars[i + 1] {
        var swapped = rawChars
        swapped.swapAt(i, i + 1)
        if let replayed = replay(swapped, engine: engine, config: obs.engineConfig) {
          var lp = logPTransposition
          if i + 1 < obs.interKeyDeltasMs.count, obs.interKeyDeltasMs[i + 1] < 70 {
            lp += logPTranspositionRolloverBonus
          }
          propose(replayed, channel: .transposition, keyLog10P: lp)
        }
      }
    }

    // C4a: Fat-finger extra adjacent key (`fgox → gõ`, `bạnf` etc.)
    if !outputIsKnownWord, rawChars.count >= 3, rawChars.count <= 11 {
      for i in rawChars.indices {
        let extra = rawChars[i]
        let adjLeft =
          obs.isQwertyLayout && i > 0 && KeyboardGeometry.isAdjacent(extra, rawChars[i - 1])
        let adjRight =
          obs.isQwertyLayout && i + 1 < rawChars.count
          && KeyboardGeometry.isAdjacent(extra, rawChars[i + 1])
        guard adjLeft || adjRight else { continue }
        var trimmed = rawChars
        trimmed.remove(at: i)
        if let replayed = replay(trimmed, engine: engine, config: obs.engineConfig) {
          propose(replayed, channel: .fatFingerInsert, keyLog10P: logPFatFingerExtra)
        }
      }

      // Also check single extra adjacent char on `outputChars` when marks were already applied (`khôg` no, `khôngf` -> `không`)
      for i in outputChars.indices {
        let extra = outputChars[i]
        guard extra.isASCII else { continue }
        let leftBase = i > 0 ? stripSingleChar(outputChars[i - 1]) : nil
        let rightBase = i + 1 < outputChars.count ? stripSingleChar(outputChars[i + 1]) : nil
        let adjLeft =
          obs.isQwertyLayout && leftBase.map { KeyboardGeometry.isAdjacent(extra, $0) } == true
        let adjRight =
          obs.isQwertyLayout && rightBase.map { KeyboardGeometry.isAdjacent(extra, $0) } == true
        guard adjLeft || adjRight else { continue }
        var trimmed = outputChars
        trimmed.remove(at: i)
        propose(String(trimmed), channel: .fatFingerInsert, keyLog10P: logPFatFingerExtra)
      }
    }

    // C4b: Missing 1 letter (ONLY for non-words like `khôg → không`, `đag → đang`, `trog → trong`, `phuwowg → phương`, `cugx → cũng`)
    if !outputIsKnownWord, outputChars.count >= 2, outputChars.count <= 9 {
      // Fast targeted insertion on outputChars (handles marked non-words: `khôg`, `đag`, `trog`, `mìh`)
      for pos in 0...outputChars.count {
        for ch in insertionAlphabet {
          var inserted = outputChars
          inserted.insert(ch, at: pos)
          let isCommonDrop =
            (ch == "n" && pos < outputChars.count
              && (outputChars[pos] == "g" || outputChars[pos] == "h"))
            || (ch == "h" && pos > 0 && "cntkpg".contains(outputChars[pos - 1]))
            || (pos == outputChars.count && "nghtcmp".contains(ch))
          let lp = isCommonDrop ? logPMissingKeyCommon : logPMissingKeyGeneral
          propose(String(inserted), channel: .missingKey, keyLog10P: lp)
        }
      }

      // Raw-ASCII missing-key replay (`phuwowg → phuwowng → phương`, `cugx → cungx → cũng`, `khoog → khoong → không`)
      if canonicalOutput.allSatisfy(\.isASCII), rawChars.count >= 3, rawChars.count <= 10 {
        let rawInsertSet: [Character] = Array("nhgctmaeiou")
        for pos in 0...rawChars.count {
          for ch in rawInsertSet {
            let isHighValue =
              (ch == "n" && pos < rawChars.count
                && (rawChars[pos] == "g" || rawChars[pos] == "h"))
              || (ch == "h" && pos > 0 && "cntkpg".contains(rawChars[pos - 1]))
              || ("aeiou".contains(ch) && pos > 0 && pos < rawChars.count)
              || (pos == rawChars.count && "nghtcmp".contains(ch))
            guard isHighValue else { continue }
            var inserted = rawChars
            inserted.insert(ch, at: pos)
            if let replayed = replay(inserted, engine: engine, config: obs.engineConfig) {
              let lp = (ch == "n" || ch == "h") ? logPMissingKeyCommon : logPMissingKeyGeneral
              propose(replayed, channel: .missingKey, keyLog10P: lp)
            }
          }
        }
      }
    }

    // C4c: QWERTY adjacent key substitution (`chubg → chung`, `khôbg → không`)
    if obs.isQwertyLayout, rawChars.count >= 3, rawChars.count <= 10 {
      // On rawKeys (handles `chubg → chung`, `viejc` no, `nhuwbg → nhưng`)
      for i in rawChars.indices {
        guard let neighbors = qwertyNeighbors[rawChars[i]] else { continue }
        for (nb, dist) in neighbors {
          var sub = rawChars
          sub[i] = nb
          if let replayed = replay(sub, engine: engine, config: obs.engineConfig) {
            let penalty = Float(dist * dist) * 0.22
            propose(replayed, channel: .adjacentSub, keyLog10P: logPAdjacentSubBase - penalty)
          }
        }
      }

      // On outputChars for ASCII consonant positions (`khôbg → không`, `cũbg → cũng`)
      if !outputIsKnownWord, outputChars.count >= 3 {
        for i in outputChars.indices {
          guard outputChars[i].isASCII, let neighbors = qwertyNeighbors[outputChars[i]] else {
            continue
          }
          for (nb, dist) in neighbors {
            var sub = outputChars
            sub[i] = nb
            let penalty = Float(dist * dist) * 0.22
            propose(String(sub), channel: .adjacentSub, keyLog10P: logPAdjacentSubBase - penalty)
          }
        }
      }
    }

    // C5: Single Tone / Diacritic / Đ Slip (`đươc → được`, `viêt → việt`, `hộc → học`, `cò → có`, `tối → tôi`, `ròi → rồi`)
    generateDiacriticVariants(
      canonicalOutput: canonicalOutput,
      outputIsValidVi: outputIsValidVi,
      obs: obs,
      propose: { cand, lp in
        propose(cand, channel: .diacriticSlip, keyLog10P: lp)
      }
    )

    // Keep candidate 0 as `.keep`, then sort alternatives by emission score descending and cap size
    var result: [LatticeCandidate] = [keepCandidate]
    var others = bestByText.values.filter { $0.canonicalText != canonicalOutput }
    others.sort { $0.keyLog10P > $1.keyLog10P }
    if others.count > 24 {
      others.removeLast(others.count - 24)
    }
    result.append(contentsOf: others)
    return result
  }

  // MARK: - Helpers

  private static func replay(
    _ chars: [Character],
    engine: TypingMethod,
    config: EngineConfig
  ) -> String? {
    guard !chars.isEmpty else { return nil }
    var state = TiengVietState.empty(config: config)
    for ch in chars {
      let prevTone = state.dauThanh
      let res = engine.push(char: ch, state: state)
      switch res {
      case .insertRaw(let next), .applyMark(let next):
        // Reject silent tone overwrites (`cufx → cũ`, `goxf → gò`) produced by spurious substitutions
        if prevTone != .bang && next.dauThanh != prevTone {
          return nil
        }
        state = next
      case .toggleToRaw, .recover:
        return nil
      }
    }
    guard !state.needsRecovery,
      state.thanhPhanTieng.nucleus != .none,
      TiengVietValidator.isValidFinalSyllable(state)
    else { return nil }
    return state.transformed
  }

  private static func stripSingleChar(_ ch: Character) -> Character? {
    if ch.isASCII { return ch }
    let stripped = TypoClassifier.stripDiacritics(String(ch))
    return stripped.first
  }

  /// Generates 1-step tone, mũ/móc/trăng, and đ variants from a decomposed Vietnamese syllable.
  private static func generateDiacriticVariants(
    canonicalOutput: String,
    outputIsValidVi: Bool,
    obs: WordObservation,
    propose: (String, Float) -> Void
  ) {
    let stripped = TypoClassifier.stripDiacritics(canonicalOutput)
    guard (2...8).contains(stripped.count),
      stripped.allSatisfy({ $0.isASCII && $0.isLetter })
    else { return }

    let baseChars = Array(stripped)
    let parsed = TiengVietParser.parse(baseChars, config: obs.engineConfig)
    guard parsed.nucleus != .none, parsed.conLai.isEmpty else { return }

    let (currentTone, currentMu, currentGachD) = extractMarks(from: canonicalOutput)

    let allTones: [DauThanh] = [.bang, .sac, .huyen, .hoi, .nga, .nang]
    let allMus: [DauMu] = [.khongMu, .muUp, .muMoc, .muNgua]

    // Stop-coda missing tone (`đươc → được`, `viêt → việt/viết`, `thêp → thép`): non-word with bang tone!
    let isMissingStopTone =
      !outputIsValidVi
      && currentTone == .bang
      && [.c, .ch, .p, .t].contains(parsed.coda)

    func render(tone: DauThanh, mu: DauMu, gachD: Bool) -> String {
      TiengVietTransformer.transform(
        thanhPhanTieng: parsed,
        dauThanh: tone,
        dauMu: mu,
        gachD: gachD,
        mocCaHai: parsed.chuaNguyenAmUO && mu == .muMoc,
        tonePlacement: .firstVowel
      )
    }

    // 1. Vary tone only (keep currentMu & currentGachD)
    for tone in allTones where tone != currentTone {
      let lp: Float
      if isMissingStopTone {
        lp = logPDiacriticInvalidStopCoda
      } else if areAdjacentToneKeys(
        currentTone, tone, method: obs.typingMethod, isQwerty: obs.isQwertyLayout)
      {
        lp = logPDiacriticAdjacentTone
      } else {
        lp = logPDiacriticSingleMark
      }
      propose(render(tone: tone, mu: currentMu, gachD: currentGachD), lp)
    }

    // 2. Vary mũ/móc/trăng only (keep currentTone & currentGachD): `hộc → học`, `ròi → rồi`, `khong → không`, `đưoc → được`
    for mu in allMus where mu != currentMu {
      // Slightly cheaper if the current syllable was invalid (`đưoc`, `ngưoi`, `tiêng`)
      let lp: Float = outputIsValidVi ? logPDiacriticSingleMark : (logPDiacriticSingleMark + 0.55)
      propose(render(tone: currentTone, mu: mu, gachD: currentGachD), lp)
    }

    // 3. Vary đ stroke only (`d ↔ đ`): `dang → đang`
    if baseChars.first == "d" {
      let lp: Float =
        outputIsValidVi ? (logPDiacriticSingleMark - 0.15) : (logPDiacriticSingleMark + 0.45)
      propose(render(tone: currentTone, mu: currentMu, gachD: !currentGachD), lp)
    }

    // 4. For invalid non-word syllables with missing tone + missing mu (e.g. `ngưoi` -> `người`, `duơc` -> `được`):
    if !outputIsValidVi {
      for mu in allMus where mu != currentMu {
        for tone in allTones where tone != currentTone {
          propose(render(tone: tone, mu: mu, gachD: currentGachD), logPDiacriticSingleMark - 0.35)
        }
      }
    }
  }

  /// Extracts `(DauThanh, DauMu, gachD)` from a lowercase NFC Vietnamese string.
  private static func extractMarks(from word: String) -> (DauThanh, DauMu, Bool) {
    var tone: DauThanh = .bang
    var mu: DauMu = .khongMu
    let gachD = word.first == "đ"

    for scalar in word.decomposedStringWithCanonicalMapping.unicodeScalars {
      switch scalar.value {
      case 0x0301: tone = .sac
      case 0x0300: tone = .huyen
      case 0x0309: tone = .hoi
      case 0x0303: tone = .nga
      case 0x0323: tone = .nang
      case 0x0302: mu = .muUp
      case 0x031B: mu = .muMoc
      case 0x0306: mu = .muNgua
      default: break
      }
    }
    return (tone, mu, gachD)
  }

  private static func areAdjacentToneKeys(
    _ a: DauThanh, _ b: DauThanh, method: TypingMethods, isQwerty: Bool
  ) -> Bool {
    guard a != .bang, b != .bang else { return false }
    if method == .vni {
      let map: [DauThanh: Int] = [.sac: 1, .huyen: 2, .hoi: 3, .nga: 4, .nang: 5]
      guard let ka = map[a], let kb = map[b] else { return false }
      return abs(ka - kb) == 1
    }
    guard isQwerty else { return false }
    let map: [DauThanh: Character] = [.sac: "s", .huyen: "f", .hoi: "r", .nga: "x", .nang: "j"]
    guard let ka = map[a], let kb = map[b] else { return false }
    return KeyboardGeometry.isAdjacent(ka, kb)
  }
}
