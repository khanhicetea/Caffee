//
//  TiengVietParser.swift
//  Caffee
//
//  Hàm thuần phân tích âm tiết tiếng Việt (Pure zero-String-allocation parsing functions)
//

import Foundation

/// TiengVietParser - Hàm thuần phân tích, không có side effects
///
/// Chuyển đổi mảng ký tự chưa có dấu thành cấu trúc ThanhPhanTieng
/// Quy trình: Phụ âm đầu → Nguyên âm → Phụ âm cuối → Phần dư
public enum TiengVietParser {

  // MARK: - API chính

  /// Phân tích chuỗi ký tự thành các thành phần âm tiết tiếng Việt
  /// - Parameters:
  ///   - chuKhongDau: Mảng ký tự chưa có dấu (từ bàn phím)
  ///   - config: Cấu hình engine (phụ âm ngoại lai)
  /// - Returns: ThanhPhanTieng với các thành phần đã phân tích
  public static func parse(_ chuKhongDau: [Character], config: EngineConfig = EngineConfig())
    -> ThanhPhanTieng
  {
    var result = ThanhPhanTieng()
    let count = chuKhongDau.count
    guard count > 0 else { return result }

    var index = 0

    // Bước 1: Tách phụ âm đầu bằng flat ASCII Trie (zero String allocation)
    if let match = TiengViet.phuAmDauTrie(allowForeign: config.allowForeignConsonants)
      .matchLongestPrefix(in: chuKhongDau, from: index)
    {
      result.onset = Onset(rawValue: UInt8(match.id)) ?? .none
      result.phuAmDau = Array(chuKhongDau[index..<(index + match.length)])
      index += match.length
    }

    // Trường hợp đặc biệt "qu" + "yu" (quỵu): sau phụ âm "qu", "yu" là phần vần của "uyu"
    // mà không chấp nhận "yu" trần sau các phụ âm khác (tyus, yus vẫn phải recovery).
    if result.onset == .qu,
      index + 2 <= count,
      isASCIILower(chuKhongDau[index], expected: 0x79),  // 'y'
      isASCIILower(chuKhongDau[index + 1], expected: 0x75)  // 'u'
    {
      result.nucleus = .yu
      result.nguyenAm = [chuKhongDau[index], chuKhongDau[index + 1]]
      index += 2
      if let codaMatch = TiengViet.PhuAmCuoiTrie.matchLongestPrefix(in: chuKhongDau, from: index) {
        result.coda = Coda(rawValue: UInt8(codaMatch.id)) ?? .none
        result.phuAmCuoi = Array(chuKhongDau[index..<(index + codaMatch.length)])
        index += codaMatch.length
      }
      if index < count {
        result.conLai = Array(chuKhongDau[index..<count])
      }
      return result
    }

    // Bước 2-4: Tách nguyên âm, phụ âm cuối, phần dư
    finishParsing(result: &result, chars: chuKhongDau, from: index)

    // Xử lý đặc biệt cho "gi":
    // Trie ban đầu match "gi" như phụ âm ghép, nhưng trong tiếng Việt "gi" có ngữ nghĩa kép:
    // - Phụ âm "gi": gia, giá, giáng, giữ (gi + nguyên âm)
    // - Phụ âm "g" + nguyên âm "i": gì, gin, giếng, giết (g + i...)
    if result.onset == .gi {
      switch classifyGi(
        chars: chuKhongDau,
        iIndex: 1,
        originalNucleus: result.nucleus,
        originalCoda: result.coda
      ) {
      case .splitG:
        // "g" là phụ âm, "i" ghép vào nhóm nguyên âm
        result.onset = .g
        result.phuAmDau = [chuKhongDau[0]]
        if result.nucleus == .none {
          // "gi", "gin" → g + i, g + i + n (coda & conLai đã được tách từ vị trí 2)
          result.nucleus = .i
          result.nguyenAm = [chuKhongDau[1]]
        } else {
          // "giếng" → g + iê + ng, "giết" → g + iê + t
          result.nucleus = .none
          result.coda = .none
          result.nguyenAm = []
          result.phuAmCuoi = []
          result.conLai = []
          result.chuaNguyenAmUO = false
          finishParsing(result: &result, chars: chuKhongDau, from: 1)
        }

      case .keepGi:
        // "gi" giữ nguyên là phụ âm ghép
        // "gia" → gi + a, "giáng" → gi + a + ng, "giữ" → gi + ư
        break
      }
    }

    return result
  }

  // MARK: - Hàm nội bộ

  @inline(__always)
  private static func isASCIILower(_ char: Character, expected: UInt8) -> Bool {
    guard let ascii = char.asciiValue else { return false }
    return (ascii | 0x20) == expected
  }

  /// Tiếp tục phân tích sau khi đã tách phụ âm đầu (trực tiếp trên chỉ số của `chars`).
  private static func finishParsing(
    result: inout ThanhPhanTieng,
    chars: [Character],
    from startIndex: Int
  ) {
    var index = startIndex
    let count = chars.count

    // Bước 2: Tách nguyên âm bằng Trie
    if index < count,
      let match = TiengViet.NguyenAmTrie.matchLongestPrefix(in: chars, from: index)
    {
      let nucleus = Nucleus(rawValue: UInt8(match.id)) ?? .none
      result.nucleus = nucleus
      result.nguyenAm = Array(chars[index..<(index + match.length)])
      result.chuaNguyenAmUO = nucleus.containsUO
      index += match.length
    }

    // Bước 3: Tách phụ âm cuối bằng Trie
    if index < count,
      let match = TiengViet.PhuAmCuoiTrie.matchLongestPrefix(in: chars, from: index)
    {
      result.coda = Coda(rawValue: UInt8(match.id)) ?? .none
      result.phuAmCuoi = Array(chars[index..<(index + match.length)])
      index += match.length
    }

    // Bước 4: Phần còn lại (không thuộc âm tiết tiếng Việt hợp lệ)
    if index < count {
      result.conLai = Array(chars[index..<count])
    }
  }

  // MARK: - Phân loại "gi"

  private enum GiClassification {
    case splitG
    case keepGi
  }

  /// Quyết định cách xử lý "gi" dựa trên ngữ cảnh phía sau:
  /// 1. Không có nguyên âm sau → tách "g" + "i"
  /// 2. Có nguyên âm nhưng không có phụ âm cuối → giữ "gi"
  /// 3. Có nguyên âm + phụ âm cuối → thử ghép "i" vào nguyên âm; nếu hợp lệ (ie+ng) → tách "g"
  private static func classifyGi(
    chars: [Character],
    iIndex: Int,
    originalNucleus: Nucleus,
    originalCoda: Coda
  ) -> GiClassification {
    if originalNucleus == .none {
      return .splitG
    }
    if originalCoda == .none {
      return .keepGi
    }

    var probe = ThanhPhanTieng()
    finishParsing(result: &probe, chars: chars, from: iIndex)

    if probe.coda != .none && !TiengVietValidator.needsRecovery(probe) {
      return .splitG
    }

    return .keepGi
  }
}
