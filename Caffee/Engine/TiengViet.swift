//
//  TiengViet.swift
//  Caffee
//
//  Created by KhanhIceTea on 24/02/2024.
//

// MARK: - Kiến trúc Engine tiếng Việt (Vietnamese Input Engine Architecture)
//
// ┌─────────────────────────────────────────────────────────────────────────────┐
// │                        LUỒNG XỬ LÝ (Processing Flow)                        │
// │                                                                              │
// │  Bàn phím (Keyboard Input)                                                   │
// │       │                                                                      │
// │       ▼                                                                      │
// │  ┌─────────────┐    ┌──────────────────┐                                     │
// │  │ Telex/VNI   │───▶│ TiengVietState   │  Container trạng thái bất biến      │
// │  │ (phương     │    │ - chuKhongDau    │  Mỗi mutation trả về state mới      │
// │  │  thức gõ)   │    │ - dauThanh       │                                     │
// │  └─────────────┘    │ - dauMu          │                                     │
// │                     │ - gachD          │                                     │
// │                     └────────┬─────────┘                                     │
// │                              │                                               │
// │                              ▼                                               │
// │                     ┌──────────────────┐                                     │
// │                     │ TiengVietParser  │  Hàm thuần: [Character] → TPT       │
// │                     └────────┬─────────┘                                     │
// │                              │                                               │
// │                              ▼                                               │
// │                     ┌──────────────────┐                                     │
// │                     │ ThanhPhanTieng   │  Các thành phần âm tiết đã phân     │
// │                     │ - onset/phuAmDau │  tích: Phụ âm đầu + Nguyên âm +     │
// │                     │ - nucleus/ngAm   │  Phụ âm cuối + Phần dư              │
// │                     │ - coda/phuAmCuoi │                                     │
// │                     │ - conLai         │                                     │
// │                     └────────┬─────────┘                                     │
// │                              │                                               │
// │              ┌───────────────┼───────────────┐                               │
// │              ▼                               ▼                               │
// │     ┌──────────────────┐           ┌──────────────────┐                      │
// │     │TiengVietValidator│           │TiengVietTransform│                      │
// │     │ - needsRecovery  │           │ - transform()    │                      │
// │     └────────┬─────────┘           └────────┬─────────┘                      │
// │              │                              │                                │
// │              ▼                              ▼                                │
// │     Nếu âm tiết không hợp lệ       Chuỗi tiếng Việt                          │
// │     → Dùng chuỗi gốc               có dấu                                    │
// │                                                                              │
// └─────────────────────────────────────────────────────────────────────────────┘

import Foundation

// MARK: - Enums (Dấu tiếng Việt)

/// DauThanh - 6 thanh điệu tiếng Việt
public enum DauThanh: Sendable, Equatable, Hashable {
  case bang  // Thanh ngang (không dấu)
  case sac  // Thanh sắc (´)
  case huyen  // Thanh huyền (`)
  case hoi  // Thanh hỏi (ˀ)
  case nga  // Thanh ngã (~)
  case nang  // Thanh nặng (.)
}

/// DauMu - Dấu phụ trên nguyên âm
public enum DauMu: Sendable, Equatable, Hashable {
  case khongMu  // Không có dấu phụ
  case muUp  // Mũ (^): â, ê, ô
  case muMoc  // Móc (˘): ư, ơ
  case muNgua  // Trăng (˘): ă
}

// MARK: - Compact Phonological Enums (Zero-Allocation Engine Core)

/// Compact identifier for Vietnamese (and optional foreign) initial consonants.
public enum Onset: UInt8, CaseIterable, Equatable, Hashable, Sendable {
  case none = 0
  // Single Vietnamese onsets
  case b, c, d, g, h, k, l, m, n, p, q, r, s, t, v, x
  // Multi-letter Vietnamese onsets
  case ch, gh, gi, kh, ng, ngh, nh, ph, qu, th, tr
  // Foreign onsets (optional via EngineConfig.allowForeignConsonants)
  case f, j, w, z

  /// Lowercase ASCII pattern (empty for `.none`).
  public var pattern: String {
    switch self {
    case .none: ""
    case .b: "b"
    case .c: "c"
    case .d: "d"
    case .g: "g"
    case .h: "h"
    case .k: "k"
    case .l: "l"
    case .m: "m"
    case .n: "n"
    case .p: "p"
    case .q: "q"
    case .r: "r"
    case .s: "s"
    case .t: "t"
    case .v: "v"
    case .x: "x"
    case .ch: "ch"
    case .gh: "gh"
    case .gi: "gi"
    case .kh: "kh"
    case .ng: "ng"
    case .ngh: "ngh"
    case .nh: "nh"
    case .ph: "ph"
    case .qu: "qu"
    case .th: "th"
    case .tr: "tr"
    case .f: "f"
    case .j: "j"
    case .w: "w"
    case .z: "z"
    }
  }

  /// True for foreign consonants (f, j, w, z).
  @inline(__always)
  public var isForeign: Bool {
    switch self {
    case .f, .j, .w, .z: true
    default: false
    }
  }

  /// True when this onset may precede standalone Telex `w` → `ư`.
  @inline(__always)
  public var canPrecedeStandaloneU: Bool {
    switch self {
    case .q, .qu, .gh, .ngh, .z, .w, .j, .f: false
    default: true
    }
  }

  /// True when this onset (accounting for `d` → `đ`) is valid before the `oe` glide rime.
  @inline(__always)
  public func isValidBeforeOe(gachD: Bool) -> Bool {
    switch self {
    case .none, .h, .kh, .l, .ng, .nh, .t, .th, .x, .ch, .tr, .qu:
      true
    case .d:
      gachD
    default:
      false
    }
  }
}

/// Compact identifier for bare (unmarked) Vietnamese vowel clusters.
public enum Nucleus: UInt8, CaseIterable, Equatable, Hashable, Sendable {
  case none = 0
  // Single vowels
  case a, e, i, o, u, y
  // Digraphs and triphthongs
  case ai, ao, au, ay
  case eo, eu
  case ia, ie, ieu, iu
  case oa, oai, oao, oay, oe, oeo, oi, oo
  case ua, uay, ue, ui, uo, uoi, uou, uu, uy, uya, uye, uyu
  case ye, yeu
  /// Special nucleus only valid after onset `qu` (e.g. `quỵu`).
  case yu

  /// Lowercase ASCII pattern (empty for `.none`).
  public var pattern: String {
    switch self {
    case .none: ""
    case .a: "a"
    case .e: "e"
    case .i: "i"
    case .o: "o"
    case .u: "u"
    case .y: "y"
    case .ai: "ai"
    case .ao: "ao"
    case .au: "au"
    case .ay: "ay"
    case .eo: "eo"
    case .eu: "eu"
    case .ia: "ia"
    case .ie: "ie"
    case .ieu: "ieu"
    case .iu: "iu"
    case .oa: "oa"
    case .oai: "oai"
    case .oao: "oao"
    case .oay: "oay"
    case .oe: "oe"
    case .oeo: "oeo"
    case .oi: "oi"
    case .oo: "oo"
    case .ua: "ua"
    case .uay: "uay"
    case .ue: "ue"
    case .ui: "ui"
    case .uo: "uo"
    case .uoi: "uoi"
    case .uou: "uou"
    case .uu: "uu"
    case .uy: "uy"
    case .uya: "uya"
    case .uye: "uye"
    case .uyu: "uyu"
    case .ye: "ye"
    case .yeu: "yeu"
    case .yu: "yu"
    }
  }

  /// True for `uo`, `uoi`, `uou` (special horn handling → `ươ`).
  @inline(__always)
  public var containsUO: Bool {
    self == .uo || self == .uoi || self == .uou
  }

  /// True for `oa`, `oe`, `uy` where `TonePlacement` selects 1st vs 2nd vowel in open syllables.
  @inline(__always)
  public var isOpenGlidePair: Bool {
    self == .oa || self == .oe || self == .uy
  }

  @inline(__always)
  public var startsWithEOrI: Bool {
    switch self {
    case .e, .eo, .eu, .i, .ia, .ie, .ieu, .iu: true
    default: false
    }
  }

  @inline(__always)
  public var startsWithEOrIOrY: Bool {
    switch self {
    case .e, .eo, .eu, .i, .ia, .ie, .ieu, .iu, .y, .ye, .yeu, .yu: true
    default: false
    }
  }

  @inline(__always)
  public var containsA: Bool {
    switch self {
    case .a, .ai, .ao, .au, .ay, .ia, .oa, .oai, .oao, .oay, .ua, .uay, .uya: true
    default: false
    }
  }

  @inline(__always)
  public var containsE: Bool {
    switch self {
    case .e, .eo, .eu, .ie, .ieu, .oe, .oeo, .ue, .uye, .ye, .yeu: true
    default: false
    }
  }

  @inline(__always)
  public var containsO: Bool {
    switch self {
    case .o, .ao, .eo, .oa, .oai, .oao, .oay, .oe, .oeo, .oi, .oo, .uo, .uoi, .uou: true
    default: false
    }
  }

  @inline(__always)
  public var containsU: Bool {
    switch self {
    case .u, .au, .eu, .ieu, .iu, .ua, .uay, .ue, .ui, .uo, .uoi, .uou, .uu, .uy, .uya, .uye,
      .uyu, .yeu, .yu:
      true
    default:
      false
    }
  }

  /// True when at least one vowel in this bare nucleus can receive `dauMu`.
  @inline(__always)
  public func acceptsMu(_ dauMu: DauMu) -> Bool {
    switch dauMu {
    case .khongMu: false
    case .muUp: containsA || containsE || containsO
    case .muMoc: containsO || containsU
    case .muNgua: containsA
    }
  }
}

/// Compact identifier for Vietnamese final consonants (codas).
public enum Coda: UInt8, CaseIterable, Equatable, Hashable, Sendable {
  case none = 0
  case c = 1
  case ch = 2
  case m = 3
  case n = 4
  case ng = 5
  case nh = 6
  case p = 7
  case t = 8

  /// Lowercase ASCII pattern (empty for `.none`).
  public var pattern: String {
    switch self {
    case .none: ""
    case .c: "c"
    case .ch: "ch"
    case .m: "m"
    case .n: "n"
    case .ng: "ng"
    case .nh: "nh"
    case .p: "p"
    case .t: "t"
    }
  }

  /// Single-bit representation for fast `UInt8` bitmask validation.
  @inline(__always)
  public var bit: UInt8 {
    self == .none ? 0 : (1 << (rawValue - 1))
  }

  /// Stop codas (`c`, `ch`, `p`, `t`) only permit `sac` or `nang` tone in final syllables.
  @inline(__always)
  public var isStop: Bool {
    switch self {
    case .c, .ch, .p, .t: true
    default: false
    }
  }
}

// MARK: - ThanhPhanTieng (Các thành phần âm tiết)

/// ThanhPhanTieng - Các thành phần đã phân tích của âm tiết tiếng Việt
///
/// Cấu trúc âm tiết tiếng Việt: Phụ âm đầu + Nguyên âm + Phụ âm cuối
public struct ThanhPhanTieng: Sendable {
  /// Phụ âm đầu dạng enum (zero-allocation lookup)
  public var onset: Onset = .none
  /// Nguyên âm gốc dạng enum (zero-allocation lookup)
  public var nucleus: Nucleus = .none
  /// Phụ âm cuối dạng enum (zero-allocation lookup)
  public var coda: Coda = .none

  /// Phụ âm đầu: b, c, ch, d, đ, g, gh, gi, h, k, kh, l, m, n, ng, ngh, nh, p, ph, qu, r, s, t, th, tr, v, x
  public var phuAmDau: [Character] = []
  /// Nguyên âm: a, ă, â, e, ê, i, o, ô, ơ, u, ư, y và các nguyên âm ghép
  public var nguyenAm: [Character] = []
  /// Phụ âm cuối: c, ch, m, n, ng, nh, p, t
  public var phuAmCuoi: [Character] = []
  /// Phần còn lại (không thuộc âm tiết tiếng Việt hợp lệ)
  public var conLai: [Character] = []

  /// Vị trí nguyên âm có dấu phụ (-1 nếu chưa đặt)
  public var viTriDauMu = -1
  /// Cờ: chứa nguyên âm "uo" (xử lý đặc biệt dấu móc → "ươ")
  public var chuaNguyenAmUO = false

  public init() {}

  /// Kiểm tra nguyên âm có chứa ít nhất một ký tự trong danh sách không
  public func nguyenAmChua1KyTu(mangKyTu: [Character]) -> Bool {
    mangKyTu.contains { nguyenAm.contains($0) }
  }
}

// MARK: - TiengViet (Namespace cho hằng số và bảng chuyển đổi phẳng)

/// TiengViet - Hằng số ngôn ngữ học và quy tắc chuyển đổi tiếng Việt
public enum TiengViet {

  // MARK: - Flat ASCII Tries (lowercase-only, case-insensitive lookup)

  private static let phuAmDauTrieVietnamese: Trie = {
    var trie = Trie()
    for onset in Onset.allCases where onset != .none && !onset.isForeign {
      trie.insert(onset.pattern, id: Int(onset.rawValue))
    }
    return trie
  }()

  private static let phuAmDauTrieForeign: Trie = {
    var trie = Trie()
    for onset in Onset.allCases where onset != .none {
      trie.insert(onset.pattern, id: Int(onset.rawValue))
    }
    return trie
  }()

  /// Trie phụ âm đầu, đã dựng sẵn cho cả hai cấu hình (không có trạng thái toàn cục).
  public static func phuAmDauTrie(allowForeign: Bool) -> Trie {
    allowForeign ? phuAmDauTrieForeign : phuAmDauTrieVietnamese
  }

  /// Trie nguyên âm (không bao gồm `yu` vì `yu` chỉ hợp lệ sau `qu`).
  public static let NguyenAmTrie: Trie = {
    var trie = Trie()
    for nucleus in Nucleus.allCases where nucleus != .none && nucleus != .yu {
      trie.insert(nucleus.pattern, id: Int(nucleus.rawValue))
    }
    return trie
  }()

  /// Trie phụ âm cuối (`c`, `ch`, `m`, `n`, `ng`, `nh`, `p`, `t`).
  public static let PhuAmCuoiTrie: Trie = {
    var trie = Trie()
    for coda in Coda.allCases where coda != .none {
      trie.insert(coda.pattern, id: Int(coda.rawValue))
    }
    return trie
  }()

  // MARK: - Flat Switch Conversion Tables (Zero Dictionary Hashing)

  /// Chuyển đổi gạch ngang chữ D: `d → đ`, `D → Đ`.
  @inline(__always)
  public static func applyGachD(to char: Character) -> Character? {
    guard let ascii = char.asciiValue else { return nil }
    switch ascii {
    case 0x64: return "đ"  // 'd'
    case 0x44: return "Đ"  // 'D'
    default: return nil
    }
  }

  /// Áp dụng dấu phụ (`^`, móc, trăng) lên nguyên âm gốc.
  @inline(__always)
  public static func applyMu(_ dauMu: DauMu, to char: Character) -> Character? {
    guard let ascii = char.asciiValue else { return nil }
    switch dauMu {
    case .khongMu:
      return nil
    case .muUp:
      switch ascii {
      case 0x61: return "â"  // 'a'
      case 0x65: return "ê"  // 'e'
      case 0x6F: return "ô"  // 'o'
      case 0x41: return "Â"  // 'A'
      case 0x45: return "Ê"  // 'E'
      case 0x4F: return "Ô"  // 'O'
      default: return nil
      }
    case .muNgua:
      switch ascii {
      case 0x61: return "ă"  // 'a'
      case 0x41: return "Ă"  // 'A'
      default: return nil
      }
    case .muMoc:
      switch ascii {
      case 0x6F: return "ơ"  // 'o'
      case 0x75: return "ư"  // 'u'
      case 0x4F: return "Ơ"  // 'O'
      case 0x55: return "Ư"  // 'U'
      default: return nil
      }
    }
  }

  /// Áp dụng dấu thanh (sắc, huyền, hỏi, ngã, nặng) lên nguyên âm (có hoặc không có dấu phụ).
  @inline(__always)
  public static func applyTone(_ dauThanh: DauThanh, to char: Character) -> Character? {
    guard dauThanh != .bang,
      char.unicodeScalars.count == 1,
      let scalar = char.unicodeScalars.first
    else { return nil }

    switch dauThanh {
    case .bang:
      return nil
    case .sac:
      switch scalar {
      case "a": return "á"
      case "â": return "ấ"
      case "ă": return "ắ"
      case "e": return "é"
      case "ê": return "ế"
      case "i": return "í"
      case "o": return "ó"
      case "ô": return "ố"
      case "ơ": return "ớ"
      case "u": return "ú"
      case "ư": return "ứ"
      case "y": return "ý"
      case "A": return "Á"
      case "Â": return "Ấ"
      case "Ă": return "Ắ"
      case "E": return "É"
      case "Ê": return "Ế"
      case "I": return "Í"
      case "O": return "Ó"
      case "Ô": return "Ố"
      case "Ơ": return "Ớ"
      case "U": return "Ú"
      case "Ư": return "Ứ"
      case "Y": return "Ý"
      default: return nil
      }
    case .huyen:
      switch scalar {
      case "a": return "à"
      case "â": return "ầ"
      case "ă": return "ằ"
      case "e": return "è"
      case "ê": return "ề"
      case "i": return "ì"
      case "o": return "ò"
      case "ô": return "ồ"
      case "ơ": return "ờ"
      case "u": return "ù"
      case "ư": return "ừ"
      case "y": return "ỳ"
      case "A": return "À"
      case "Â": return "Ầ"
      case "Ă": return "Ằ"
      case "E": return "È"
      case "Ê": return "Ề"
      case "I": return "Ì"
      case "O": return "Ò"
      case "Ô": return "Ồ"
      case "Ơ": return "Ờ"
      case "U": return "Ù"
      case "Ư": return "Ừ"
      case "Y": return "Ỳ"
      default: return nil
      }
    case .hoi:
      switch scalar {
      case "a": return "ả"
      case "â": return "ẩ"
      case "ă": return "ẳ"
      case "e": return "ẻ"
      case "ê": return "ể"
      case "i": return "ỉ"
      case "o": return "ỏ"
      case "ô": return "ổ"
      case "ơ": return "ở"
      case "u": return "ủ"
      case "ư": return "ử"
      case "y": return "ỷ"
      case "A": return "Ả"
      case "Â": return "Ẩ"
      case "Ă": return "Ẳ"
      case "E": return "Ẻ"
      case "Ê": return "Ể"
      case "I": return "Ỉ"
      case "O": return "Ỏ"
      case "Ô": return "Ổ"
      case "Ơ": return "Ở"
      case "U": return "Ủ"
      case "Ư": return "Ử"
      case "Y": return "Ỷ"
      default: return nil
      }
    case .nga:
      switch scalar {
      case "a": return "ã"
      case "â": return "ẫ"
      case "ă": return "ẵ"
      case "e": return "ẽ"
      case "ê": return "ễ"
      case "i": return "ĩ"
      case "o": return "õ"
      case "ô": return "ỗ"
      case "ơ": return "ỡ"
      case "u": return "ũ"
      case "ư": return "ữ"
      case "y": return "ỹ"
      case "A": return "Ã"
      case "Â": return "Ẫ"
      case "Ă": return "Ẵ"
      case "E": return "Ẽ"
      case "Ê": return "Ễ"
      case "I": return "Ĩ"
      case "O": return "Õ"
      case "Ô": return "Ỗ"
      case "Ơ": return "Ỡ"
      case "U": return "Ũ"
      case "Ư": return "Ữ"
      case "Y": return "Ỹ"
      default: return nil
      }
    case .nang:
      switch scalar {
      case "a": return "ạ"
      case "â": return "ậ"
      case "ă": return "ặ"
      case "e": return "ẹ"
      case "ê": return "ệ"
      case "i": return "ị"
      case "o": return "ọ"
      case "ô": return "ộ"
      case "ơ": return "ợ"
      case "u": return "ụ"
      case "ư": return "ự"
      case "y": return "ỵ"
      case "A": return "Ạ"
      case "Â": return "Ậ"
      case "Ă": return "Ặ"
      case "E": return "Ẹ"
      case "Ê": return "Ệ"
      case "I": return "Ị"
      case "O": return "Ọ"
      case "Ô": return "Ộ"
      case "Ơ": return "Ợ"
      case "U": return "Ụ"
      case "Ư": return "Ự"
      case "Y": return "Ỵ"
      default: return nil
      }
    }
  }
}
