//
//  CompactTrigramLM.swift
//  Caffee
//
//  Zero-allocation memory-mapped (.cflm v1) Modified Kneser-Ney 3-gram Language Model.
//

import Foundation

/// Bitmask flags stored per vocabulary token inside `.cflm`.
struct VocabFlags: OptionSet, Sendable, Hashable {
  let rawValue: UInt8

  static let vietnamese = VocabFlags(rawValue: 1 << 0)
  static let english = VocabFlags(rawValue: 1 << 1)
  static let protectedAbbrev = VocabFlags(rawValue: 1 << 2)
}

/// Read-only, memory-mapped 3-gram language model (`UInt16` vocabulary + quantized log10 probs).
/// Thread-safe and lock-free after initialization.
final class CompactTrigramLM: @unchecked Sendable {
  static let unkId: UInt16 = 0
  static let bosId: UInt16 = 1
  static let eosId: UInt16 = 2

  private static let headerSize = 64
  private static let supportedVersion: UInt32 = 1

  enum LoadError: Error, Equatable {
    case invalidMagic
    case unsupportedVersion(UInt32)
    case truncatedFile
    case invalidHeader
  }

  let vocabCount: Int
  let bigramCount: Int
  let trigramCount: Int
  let unkLog10P: Float

  private let data: Data
  private let probMin: Float
  private let probScale: Float
  private let boMin: Float
  private let boScale: Float

  private let vocabOffsetsOffset: Int
  private let vocabFlagsOffset: Int
  private let stringPoolOffset: Int
  private let stringPoolBytes: Int
  private let unigramOffset: Int
  private let bigramOffset: Int
  private let trigramOffset: Int

  /// Loads a `.cflm` file using OS memory-mapping (`mappedIfSafe`).
  convenience init(contentsOf url: URL) throws {
    let mapped = try Data(contentsOf: url, options: .mappedIfSafe)
    try self.init(data: mapped)
  }

  /// Loads a `.cflm` binary directly from `Data` (supports both `mmap` and in-memory tests).
  init(data: Data) throws {
    guard data.count >= Self.headerSize else { throw LoadError.truncatedFile }

    let parsed = try data.withUnsafeBytes {
      raw -> (
        vocabCount: Int,
        bigramCount: Int,
        trigramCount: Int,
        stringPoolBytes: Int,
        probMin: Float,
        probScale: Float,
        boMin: Float,
        boScale: Float,
        unkLog10P: Float
      ) in
      guard raw[0] == 0x43, raw[1] == 0x46, raw[2] == 0x4C, raw[3] == 0x4D else {
        throw LoadError.invalidMagic
      }
      let version = Self.readUInt32(raw, at: 4)
      guard version == Self.supportedVersion else {
        throw LoadError.unsupportedVersion(version)
      }
      let vocabCount = Int(Self.readUInt32(raw, at: 8))
      let bigramCount = Int(Self.readUInt32(raw, at: 12))
      let trigramCount = Int(Self.readUInt32(raw, at: 16))
      let stringPoolBytes = Int(Self.readUInt32(raw, at: 20))
      guard vocabCount >= 3, vocabCount <= Int(UInt16.max) else {
        throw LoadError.invalidHeader
      }
      let probMin = Self.readFloat(raw, at: 24)
      let probScale = Self.readFloat(raw, at: 28)
      let boMin = Self.readFloat(raw, at: 32)
      let boScale = Self.readFloat(raw, at: 36)
      let unkLog10P = Self.readFloat(raw, at: 40)
      return (
        vocabCount, bigramCount, trigramCount, stringPoolBytes,
        probMin, probScale, boMin, boScale, unkLog10P
      )
    }

    let vocabOffsetsOff = Self.headerSize
    let vocabFlagsOff = vocabOffsetsOff + (parsed.vocabCount + 1) * 4
    let stringPoolOff = Self.align4(vocabFlagsOff + parsed.vocabCount)
    let unigramOff = Self.align4(stringPoolOff + parsed.stringPoolBytes)
    let bigramOff = unigramOff + (parsed.vocabCount + 1) * 8
    let trigramOff = bigramOff + (parsed.bigramCount + 1) * 8
    let requiredBytes = trigramOff + parsed.trigramCount * 3

    guard data.count >= requiredBytes else { throw LoadError.truncatedFile }

    self.data = data
    self.vocabCount = parsed.vocabCount
    self.bigramCount = parsed.bigramCount
    self.trigramCount = parsed.trigramCount
    self.stringPoolBytes = parsed.stringPoolBytes
    self.probMin = parsed.probMin
    self.probScale = parsed.probScale
    self.boMin = parsed.boMin
    self.boScale = parsed.boScale
    self.unkLog10P = parsed.unkLog10P
    self.vocabOffsetsOffset = vocabOffsetsOff
    self.vocabFlagsOffset = vocabFlagsOff
    self.stringPoolOffset = stringPoolOff
    self.unigramOffset = unigramOff
    self.bigramOffset = bigramOff
    self.trigramOffset = trigramOff
  }

  /// Loads the bundled `caffee-vi-en.cflm` resource from `Bundle.main` if available.
  static func loadBundled(in bundle: Bundle = .main) -> CompactTrigramLM? {
    let url =
      bundle.url(forResource: "caffee-vi-en", withExtension: "cflm")
      ?? bundle.url(forResource: "caffee-vi-en", withExtension: "cflm", subdirectory: "Resources")
    guard let url else { return nil }
    do {
      return try CompactTrigramLM(contentsOf: url)
    } catch {
      Log.smart.error("Failed to load bundled caffee-vi-en.cflm: \(String(describing: error))")
      return nil
    }
  }

  // MARK: - Tone Canonicalization (Old ↔ New Style)

  /// Maps `.secondVowel` spellings (`hoà`, `thuỷ`, `khoẻ`) to canonical `.firstVowel` (`hòa`, `thủy`, `khỏe`)
  /// so both styles share the same 3-gram statistics.
  static let secondToFirstVowelToneMap: [String: String] = [
    "hoà": "hòa", "hoá": "hóa", "hoả": "hỏa", "hoã": "hõa", "hoạ": "họa",
    "toà": "tòa", "toá": "tóa", "toả": "tỏa", "toạ": "tọa",
    "khoá": "khóa", "khoả": "khỏa", "khoẻ": "khỏe", "khoè": "khòe",
    "xoá": "xóa", "xoè": "xòe", "loá": "lóa", "loà": "lòa", "loè": "lòe",
    "nhoà": "nhòa", "nhoè": "nhòe", "đoá": "đóa", "đoà": "đòa", "đoạ": "đọa",
    "thoả": "thỏa", "thoá": "thóa", "doạ": "dọa", "loạ": "lọa",
    "choá": "chóa", "choé": "chóe", "choè": "chòe", "toé": "tóe", "toè": "tòe",
    "thuỷ": "thủy", "thuý": "thúy", "thuỳ": "thùy", "thuỵ": "thụy",
    "huỷ": "hủy", "huý": "húy", "huỳ": "hùy", "huỵ": "hụy",
    "tuý": "túy", "tuỳ": "tùy", "tuỷ": "tủy", "tuỵ": "tụy",
    "luỹ": "lũy", "luý": "lúy", "luỳ": "lùy", "luỵ": "lụy",
    "nguỵ": "ngụy", "suý": "súy", "suỳ": "sùy", "suỵ": "sụy",
    "xuý": "xúy", "xuỳ": "xùy", "xuỵ": "xụy",
    "oà": "òa", "oá": "óa", "oả": "ỏa", "oã": "õa", "oạ": "ọa",
    "oè": "òe", "oé": "óe", "oẻ": "ỏe", "uỳ": "ùy", "uý": "úy", "uỷ": "ủy", "uỹ": "ũy", "uỵ": "ụy",
    "quí": "quý", "quì": "quỳ", "quỉ": "quỷ", "quĩ": "quỹ", "quị": "quỵ",
    "mĩ": "mỹ", "kĩ": "ký", "lí": "lý", "kì": "kỳ", "tỉ": "tỷ",
  ]

  static let firstToSecondVowelToneMap: [String: String] = {
    let nonInverted: Set<String> = ["mĩ", "kĩ", "lí", "kì", "tỉ"]
    var inverse: [String: String] = [:]
    for (second, first) in secondToFirstVowelToneMap {
      // Skip quí -> quý and i/y spelling variants (standard in both tone-placement styles)
      if second.hasPrefix("qu") || nonInverted.contains(second) { continue }
      inverse[first] = second
    }
    return inverse
  }()

  /// Normalizes a token to lowercase NFC canonical tone style for LM lookup.
  static func canonicalize(_ token: String) -> String {
    let lower = token.precomposedStringWithCanonicalMapping.lowercased()
    return secondToFirstVowelToneMap[lower] ?? lower
  }

  /// Applies the user's configured `TonePlacement` onto a canonical lowercase Vietnamese syllable.
  static func applyTonePlacement(_ canonical: String, placement: TonePlacement) -> String {
    switch placement {
    case .firstVowel:
      return canonical
    case .secondVowel:
      return firstToSecondVowelToneMap[canonical] ?? canonical
    }
  }

  // MARK: - Vocabulary Lookup

  /// Zero-allocation binary search over UTF-8 tokens (`3 ..< vocabCount`).
  func tokenId(for token: String) -> UInt16? {
    let canonical = Self.canonicalize(token)
    guard !canonical.isEmpty else { return nil }
    return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> UInt16? in
      let utf8Bytes = Array(canonical.utf8)
      return utf8Bytes.withUnsafeBufferPointer { queryBuf -> UInt16? in
        guard let qBase = queryBuf.baseAddress else { return nil }
        let qLen = queryBuf.count
        let basePtr = raw.baseAddress!

        var lo = 3
        var hi = vocabCount - 1
        while lo <= hi {
          let mid = lo + ((hi - lo) >> 1)
          let start = Int(Self.readUInt32(raw, at: vocabOffsetsOffset + mid * 4))
          let end = Int(Self.readUInt32(raw, at: vocabOffsetsOffset + (mid + 1) * 4))
          let entryLen = end - start
          let entryPtr = basePtr.advanced(by: stringPoolOffset + start)

          let minLen = min(qLen, entryLen)
          let cmp = memcmp(qBase, entryPtr, minLen)
          if cmp == 0 {
            if qLen == entryLen {
              return UInt16(mid)
            } else if qLen < entryLen {
              hi = mid - 1
            } else {
              lo = mid + 1
            }
          } else if cmp < 0 {
            hi = mid - 1
          } else {
            lo = mid + 1
          }
        }
        return nil
      }
    }
  }

  func flags(for id: UInt16) -> VocabFlags {
    let idx = Int(id)
    guard idx >= 0, idx < vocabCount else { return [] }
    return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> VocabFlags in
      VocabFlags(rawValue: raw[vocabFlagsOffset + idx])
    }
  }

  func flags(for token: String) -> VocabFlags {
    guard let id = tokenId(for: token) else { return [] }
    return flags(for: id)
  }

  func isVietnamese(_ token: String) -> Bool {
    flags(for: token).contains(.vietnamese)
  }

  func isEnglish(_ token: String) -> Bool {
    flags(for: token).contains(.english)
  }

  func isProtectedAbbrev(_ token: String) -> Bool {
    flags(for: token).contains(.protectedAbbrev)
  }

  func tokenString(for id: UInt16) -> String? {
    let idx = Int(id)
    guard idx >= 0, idx < vocabCount else { return nil }
    return data.withUnsafeBytes { raw in
      let start = Int(Self.readUInt32(raw, at: vocabOffsetsOffset + idx * 4))
      let end = Int(Self.readUInt32(raw, at: vocabOffsetsOffset + (idx + 1) * 4))
      guard end >= start, stringPoolOffset + end <= raw.count else { return nil }
      let slice = raw[(stringPoolOffset + start)..<(stringPoolOffset + end)]
      return String(decoding: slice, as: UTF8.self)
    }
  }

  // MARK: - N-gram Log10 Probability Queries

  /// Returns `log10 P(w)` for token ID `w`.
  func unigramLog10P(_ w: UInt16) -> Float {
    let idx = Int(w)
    guard idx >= 3, idx < vocabCount else { return unkLog10P }
    return data.withUnsafeBytes { raw in
      let q = raw[unigramOffset + idx * 8 + 4]
      return dequantProb(q)
    }
  }

  /// Returns `log10 P(w2 | w1)` with exact backoff to unigram.
  func bigramLog10P(w1: UInt16, w2: UInt16) -> Float {
    guard w2 >= 3, Int(w2) < vocabCount else { return unkLog10P }
    guard w1 != Self.unkId, Int(w1) < vocabCount else { return unigramLog10P(w2) }

    return data.withUnsafeBytes { raw in
      let uOff = unigramOffset + Int(w1) * 8
      let start = Int(Self.readUInt32(raw, at: uOff))
      let end = Int(Self.readUInt32(raw, at: uOff + 8))

      if let biIdx = findBigramIndex(raw: raw, start: start, end: end, targetW1: w2) {
        let q = raw[bigramOffset + biIdx * 8 + 6]
        return dequantProb(q)
      }

      let bo = dequantBO(raw[uOff + 5])
      let uni = dequantProb(raw[unigramOffset + Int(w2) * 8 + 4])
      return bo + uni
    }
  }

  /// Returns `log10 P(w2 | w0, w1)` with exact 3-gram → 2-gram → 1-gram backoff.
  /// Pass `bosId` for sentence start, or `unkId` when no left context exists.
  func trigramLog10P(w0: UInt16, w1: UInt16, w2: UInt16) -> Float {
    guard w2 >= 3, Int(w2) < vocabCount else { return unkLog10P }
    guard w1 != Self.unkId, Int(w1) < vocabCount else { return unigramLog10P(w2) }
    guard w0 != Self.unkId, Int(w0) < vocabCount else {
      return bigramLog10P(w1: w1, w2: w2)
    }

    return data.withUnsafeBytes { raw in
      // 1. Find context bigram (w0, w1)
      let u0Off = unigramOffset + Int(w0) * 8
      let bStart = Int(Self.readUInt32(raw, at: u0Off))
      let bEnd = Int(Self.readUInt32(raw, at: u0Off + 8))

      if let biIdx = findBigramIndex(raw: raw, start: bStart, end: bEnd, targetW1: w1) {
        let bOff = bigramOffset + biIdx * 8
        let tStart = Int(Self.readUInt32(raw, at: bOff))
        let tEnd = Int(Self.readUInt32(raw, at: bOff + 8))

        // 2. Binary search w2 in trigram slice [tStart, tEnd)
        if let qTri = findTrigramQuant(raw: raw, start: tStart, end: tEnd, targetW2: w2) {
          return dequantProb(qTri)
        }

        // 3. Backoff using bigram's backoff weight + P(w2 | w1)
        let biBO = dequantBO(raw[bOff + 7])
        return biBO + bigramLog10PUnlocked(raw: raw, w1: w1, w2: w2)
      }

      // Context (w0, w1) not in bigram table: back off directly to P(w2 | w1)
      return bigramLog10PUnlocked(raw: raw, w1: w1, w2: w2)
    }
  }

  /// Convenience query taking optional preceding strings and candidate string.
  func trigramLog10P(prev2: String?, prev1: String?, word: String, atSentenceStart: Bool) -> Float {
    guard let w2 = tokenId(for: word) else { return unkLog10P }
    let w1: UInt16
    let w0: UInt16
    if atSentenceStart {
      w0 = Self.bosId
      w1 = Self.bosId
    } else if let p1 = prev1, let id1 = tokenId(for: p1) {
      w1 = id1
      if let p2 = prev2, let id0 = tokenId(for: p2) {
        w0 = id0
      } else {
        w0 = prev2 == nil ? Self.bosId : Self.unkId
      }
    } else {
      w0 = Self.unkId
      w1 = Self.unkId
    }
    return trigramLog10P(w0: w0, w1: w1, w2: w2)
  }

  /// Diagnostic breakdown showing which n-gram order matched (3 = trigram, 2 = bigram, 1 = unigram, 0 = OOV).
  func queryDetail(w0: UInt16, w1: UInt16, w2: UInt16) -> (log10P: Float, order: Int) {
    guard w2 >= 3, Int(w2) < vocabCount else { return (unkLog10P, 0) }
    guard w1 != Self.unkId, Int(w1) < vocabCount else { return (unigramLog10P(w2), 1) }

    return data.withUnsafeBytes { raw in
      if w0 != Self.unkId, Int(w0) < vocabCount {
        let u0Off = unigramOffset + Int(w0) * 8
        let bStart = Int(Self.readUInt32(raw, at: u0Off))
        let bEnd = Int(Self.readUInt32(raw, at: u0Off + 8))
        if let biIdx = findBigramIndex(raw: raw, start: bStart, end: bEnd, targetW1: w1) {
          let bOff = bigramOffset + biIdx * 8
          let tStart = Int(Self.readUInt32(raw, at: bOff))
          let tEnd = Int(Self.readUInt32(raw, at: bOff + 8))
          if let qTri = findTrigramQuant(raw: raw, start: tStart, end: tEnd, targetW2: w2) {
            return (dequantProb(qTri), 3)
          }
          let biBO = dequantBO(raw[bOff + 7])
          let lower = bigramDetailUnlocked(raw: raw, w1: w1, w2: w2)
          return (biBO + lower.log10P, lower.order)
        }
      }
      return bigramDetailUnlocked(raw: raw, w1: w1, w2: w2)
    }
  }

  // MARK: - Internal Low-Level Readers

  @inline(__always)
  private func dequantProb(_ q: UInt8) -> Float {
    probMin + Float(q) * probScale
  }

  @inline(__always)
  private func dequantBO(_ q: UInt8) -> Float {
    boMin + Float(q) * boScale
  }

  private func bigramLog10PUnlocked(raw: UnsafeRawBufferPointer, w1: UInt16, w2: UInt16) -> Float {
    let uOff = unigramOffset + Int(w1) * 8
    let start = Int(Self.readUInt32(raw, at: uOff))
    let end = Int(Self.readUInt32(raw, at: uOff + 8))
    if let biIdx = findBigramIndex(raw: raw, start: start, end: end, targetW1: w2) {
      return dequantProb(raw[bigramOffset + biIdx * 8 + 6])
    }
    let bo = dequantBO(raw[uOff + 5])
    let uni = dequantProb(raw[unigramOffset + Int(w2) * 8 + 4])
    return bo + uni
  }

  private func bigramDetailUnlocked(raw: UnsafeRawBufferPointer, w1: UInt16, w2: UInt16) -> (
    log10P: Float, order: Int
  ) {
    let uOff = unigramOffset + Int(w1) * 8
    let start = Int(Self.readUInt32(raw, at: uOff))
    let end = Int(Self.readUInt32(raw, at: uOff + 8))
    if let biIdx = findBigramIndex(raw: raw, start: start, end: end, targetW1: w2) {
      return (dequantProb(raw[bigramOffset + biIdx * 8 + 6]), 2)
    }
    let bo = dequantBO(raw[uOff + 5])
    let uni = dequantProb(raw[unigramOffset + Int(w2) * 8 + 4])
    return (bo + uni, 1)
  }

  @inline(__always)
  private func findBigramIndex(
    raw: UnsafeRawBufferPointer, start: Int, end: Int, targetW1: UInt16
  ) -> Int? {
    var lo = start
    var hi = end - 1
    while lo <= hi {
      let mid = lo + ((hi - lo) >> 1)
      let w1 = Self.readUInt16(raw, at: bigramOffset + mid * 8 + 4)
      if w1 == targetW1 {
        return mid
      } else if w1 < targetW1 {
        lo = mid + 1
      } else {
        hi = mid - 1
      }
    }
    return nil
  }

  @inline(__always)
  private func findTrigramQuant(
    raw: UnsafeRawBufferPointer, start: Int, end: Int, targetW2: UInt16
  ) -> UInt8? {
    var lo = start
    var hi = end - 1
    while lo <= hi {
      let mid = lo + ((hi - lo) >> 1)
      let off = trigramOffset + mid * 3
      let w2 = UInt16(raw[off]) | (UInt16(raw[off + 1]) << 8)
      if w2 == targetW2 {
        return raw[off + 2]
      } else if w2 < targetW2 {
        lo = mid + 1
      } else {
        hi = mid - 1
      }
    }
    return nil
  }

  @inline(__always)
  private static func align4(_ value: Int) -> Int {
    (value + 3) & ~3
  }

  @inline(__always)
  private static func readUInt16(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt16 {
    UInt16(raw[offset]) | (UInt16(raw[offset + 1]) << 8)
  }

  @inline(__always)
  private static func readUInt32(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
    UInt32(raw[offset])
      | (UInt32(raw[offset + 1]) << 8)
      | (UInt32(raw[offset + 2]) << 16)
      | (UInt32(raw[offset + 3]) << 24)
  }

  @inline(__always)
  private static func readFloat(_ raw: UnsafeRawBufferPointer, at offset: Int) -> Float {
    Float(bitPattern: readUInt32(raw, at: offset))
  }
}

// MARK: - In-Memory Builder (for Unit Tests & Synthetic Verification)

extension CompactTrigramLM {
  struct InMemoryToken {
    let text: String
    let flags: VocabFlags
    let log10P: Float
    let log10BO: Float
  }

  struct InMemoryBigram {
    let w0: String
    let w1: String
    let log10P: Float
    let log10BO: Float
  }

  struct InMemoryTrigram {
    let w0: String
    let w1: String
    let w2: String
    let log10P: Float
  }

  /// Builds a valid `.cflm v1` binary in memory for fast unit tests without touching disk.
  static func makeInMemory(
    tokens: [InMemoryToken],
    bigrams: [InMemoryBigram] = [],
    trigrams: [InMemoryTrigram] = [],
    unkLog10P: Float = -6.8
  ) throws -> CompactTrigramLM {
    let probMin: Float = -8.5
    let probMax: Float = 0.0
    let probScale = (probMax - probMin) / 255.0
    let boMin: Float = -4.5
    let boMax: Float = 1.5
    let boScale = (boMax - boMin) / 255.0

    func quant(_ v: Float, _ minV: Float, _ scale: Float) -> UInt8 {
      let f = (v - minV) / scale
      if f <= 0 { return 0 }
      if f >= 255 { return 255 }
      return UInt8(lroundf(f))
    }

    // Sort real tokens strictly ascending by unsigned UTF-8 bytes
    let sortedTokens = tokens.sorted { lhs, rhs in
      Array(lhs.text.utf8).lexicographicallyPrecedes(Array(rhs.text.utf8))
    }
    var vocab: [InMemoryToken] = [
      InMemoryToken(text: "<unk>", flags: [], log10P: -7.0, log10BO: 0.0),
      InMemoryToken(text: "<s>", flags: [], log10P: -7.0, log10BO: 0.0),
      InMemoryToken(text: "</s>", flags: [], log10P: -2.0, log10BO: 0.0),
    ]
    vocab.append(contentsOf: sortedTokens)

    var idMap: [String: UInt16] = [:]
    for (idx, tok) in vocab.enumerated() {
      idMap[tok.text] = UInt16(idx)
    }

    var resolvedBigrams: [(w0: UInt16, w1: UInt16, lp: Float, bo: Float)] = bigrams.compactMap {
      b in
      guard let i0 = idMap[b.w0], let i1 = idMap[b.w1] else { return nil }
      return (i0, i1, b.log10P, b.log10BO)
    }
    // Ensure every trigram context exists in bigrams
    var existingBi = Set(resolvedBigrams.map { (UInt32($0.w0) << 16) | UInt32($0.w1) })
    for t in trigrams {
      guard let i0 = idMap[t.w0], let i1 = idMap[t.w1] else { continue }
      let key = (UInt32(i0) << 16) | UInt32(i1)
      if !existingBi.contains(key) {
        existingBi.insert(key)
        resolvedBigrams.append((i0, i1, vocab[Int(i1)].log10P, 0.0))
      }
    }
    resolvedBigrams.sort { ($0.w0, $0.w1) < ($1.w0, $1.w1) }

    var resolvedTrigrams: [(w0: UInt16, w1: UInt16, w2: UInt16, lp: Float)] = trigrams.compactMap {
      t in
      guard let i0 = idMap[t.w0], let i1 = idMap[t.w1], let i2 = idMap[t.w2] else { return nil }
      return (i0, i1, i2, t.log10P)
    }
    resolvedTrigrams.sort { ($0.w0, $0.w1, $0.w2) < ($1.w0, $1.w1, $1.w2) }

    var offsets: [UInt32] = []
    var flagsData = Data()
    var stringPool = Data()
    for tok in vocab {
      offsets.append(UInt32(stringPool.count))
      stringPool.append(contentsOf: tok.text.utf8)
      flagsData.append(tok.flags.rawValue)
    }
    offsets.append(UInt32(stringPool.count))

    var out = Data()
    func appendU16(_ v: UInt16) {
      var le = v.littleEndian
      withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
    }
    func appendU32(_ v: UInt32) {
      var le = v.littleEndian
      withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
    }
    func appendF32(_ v: Float) {
      appendU32(v.bitPattern)
    }
    func pad4() {
      while out.count % 4 != 0 { out.append(0) }
    }

    // Header (64 bytes)
    out.append(contentsOf: [0x43, 0x46, 0x4C, 0x4D])
    appendU32(Self.supportedVersion)
    appendU32(UInt32(vocab.count))
    appendU32(UInt32(resolvedBigrams.count))
    appendU32(UInt32(resolvedTrigrams.count))
    appendU32(UInt32(stringPool.count))
    appendF32(probMin)
    appendF32(probScale)
    appendF32(boMin)
    appendF32(boScale)
    appendF32(unkLog10P)
    for _ in 0..<5 { appendU32(0) }

    for off in offsets { appendU32(off) }
    out.append(flagsData)
    pad4()
    out.append(stringPool)
    pad4()

    // Unigrams (V + 1)
    var bCursor = 0
    for w0 in 0..<vocab.count {
      appendU32(UInt32(bCursor))
      out.append(quant(vocab[w0].log10P, probMin, probScale))
      out.append(quant(vocab[w0].log10BO, boMin, boScale))
      appendU16(0)
      while bCursor < resolvedBigrams.count && Int(resolvedBigrams[bCursor].w0) == w0 {
        bCursor += 1
      }
    }
    appendU32(UInt32(resolvedBigrams.count))
    out.append(contentsOf: [0, 0, 0, 0])

    // Bigrams (N2 + 1)
    var tCursor = 0
    for b in resolvedBigrams {
      appendU32(UInt32(tCursor))
      appendU16(b.w1)
      out.append(quant(b.lp, probMin, probScale))
      out.append(quant(b.bo, boMin, boScale))
      while tCursor < resolvedTrigrams.count
        && resolvedTrigrams[tCursor].w0 == b.w0
        && resolvedTrigrams[tCursor].w1 == b.w1
      {
        tCursor += 1
      }
    }
    appendU32(UInt32(resolvedTrigrams.count))
    out.append(contentsOf: [0, 0, 0, 0])

    // Trigrams (N3 * 3)
    for t in resolvedTrigrams {
      appendU16(t.w2)
      out.append(quant(t.lp, probMin, probScale))
    }
    pad4()

    return try CompactTrigramLM(data: out)
  }
}
