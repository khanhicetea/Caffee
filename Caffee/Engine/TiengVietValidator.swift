//
//  TiengVietValidator.swift
//  Caffee
//
//  Kiểm tra tính hợp lệ của âm tiết tiếng Việt (zero-allocation enum & bitmask rules)
//

import Foundation

/// Compact representation of a nucleus after applying `(dauMu, mocCaHai, hasCoda)` — computed
/// without cloning `ThanhPhanTieng` or allocating strings.
public enum MarkedNucleus: Equatable, Hashable, Sendable {
  /// No diacritic was applied to any vowel in the nucleus.
  case bare(Nucleus)
  /// Applying the diacritic produced an invalid marked vowel cluster (e.g. `hôa`, `ôe`, `ưy`).
  case invalid

  // The 29 valid marked nuclei in Vietnamese (including intermediate typing steps):
  case aBreve  // ă
  case aHat  // â
  case eHat  // ê
  case oHat  // ô
  case oHorn  // ơ
  case uHorn  // ư
  case auHat  // âu
  case ayHat  // ây
  case euHat  // êu
  case oiHat  // ôi
  case oiHorn  // ơi
  case uaHorn  // ưa
  case uiHorn  // ưi
  case uuHorn  // ưu
  case ieHat  // iê
  case yeHat  // yê
  case uoHat  // uô
  case uoDoubleHorn  // ươ
  case uoSingleHorn  // uơ
  case oaBreve  // oă
  case uaHat  // uâ
  case ueHat  // uê
  case ieuHat  // iêu
  case yeuHat  // yêu
  case uoiHat  // uôi
  case uoiHorn  // ươi
  case uouHorn  // ươu
  case uayHat  // uây
  case uyeHat  // uyê

  /// Resolves the marked nucleus produced by `TiengVietTransformer.apDungDauMu` without
  /// mutating or copying character arrays.
  public static func resolve(
    nucleus: Nucleus,
    dauMu: DauMu,
    mocCaHai: Bool,
    hasCoda: Bool
  ) -> MarkedNucleus {
    switch dauMu {
    case .khongMu:
      return .bare(nucleus)

    case .muUp:
      switch nucleus {
      case .a: return .aHat
      case .e: return .eHat
      case .o: return .oHat
      case .au: return .auHat
      case .ay: return .ayHat
      case .eu: return .euHat
      case .oi: return .oiHat
      case .ie: return .ieHat
      case .ye: return .yeHat
      case .uo: return .uoHat
      case .ua: return .uaHat
      case .ue: return .ueHat
      case .ieu: return .ieuHat
      case .yeu: return .yeuHat
      case .uoi: return .uoiHat
      case .uay: return .uayHat
      case .uye: return .uyeHat
      default:
        return nucleus.acceptsMu(.muUp) ? .invalid : .bare(nucleus)
      }

    case .muMoc:
      switch nucleus {
      case .o: return .oHorn
      case .u: return .uHorn
      case .oi: return .oiHorn
      case .ua: return .uaHorn
      case .ui: return .uiHorn
      case .uu: return hasCoda ? .invalid : .uuHorn
      case .uo: return (hasCoda || mocCaHai) ? .uoDoubleHorn : .uoSingleHorn
      case .uoi: return .uoiHorn
      case .uou: return .uouHorn
      default:
        return nucleus.acceptsMu(.muMoc) ? .invalid : .bare(nucleus)
      }

    case .muNgua:
      switch nucleus {
      case .a: return .aBreve
      case .oa: return .oaBreve
      default:
        return nucleus.acceptsMu(.muNgua) ? .invalid : .bare(nucleus)
      }
    }
  }
}

/// TiengVietValidator - Kiểm tra cấu trúc âm tiết tiếng Việt
///
/// Phát hiện khi đầu vào không thể tạo thành âm tiết tiếng Việt hợp lệ,
/// kích hoạt recovery về chuỗi gốc.
public enum TiengVietValidator {

  // MARK: - Coda Bitmasks (Zero Set/Dictionary Hashing)

  private enum CodaMask {
    static let c: UInt8 = Coda.c.bit
    static let ch: UInt8 = Coda.ch.bit
    static let m: UInt8 = Coda.m.bit
    static let n: UInt8 = Coda.n.bit
    static let ng: UInt8 = Coda.ng.bit
    static let nh: UInt8 = Coda.nh.bit
    static let p: UInt8 = Coda.p.bit
    static let t: UInt8 = Coda.t.bit

    static let all: UInt8 = c | ch | m | n | ng | nh | p | t
    static let back: UInt8 = c | m | n | ng | p | t
    static let front: UInt8 = c | ch | m | n | nh | p | t
    static let mnpt: UInt8 = m | n | p | t
    static let none: UInt8 = 0
  }

  /// Returns the bitmask of valid codas for a resolved `MarkedNucleus`.
  @inline(__always)
  private static func validCodaMask(for marked: MarkedNucleus) -> UInt8 {
    switch marked {
    // Single vowels
    case .bare(.a): CodaMask.all
    case .aBreve, .aHat: CodaMask.back
    case .bare(.e): CodaMask.back
    case .eHat, .bare(.i), .bare(.y): CodaMask.front
    case .bare(.o), .oHat, .bare(.u), .uHorn: CodaMask.back
    case .oHorn: CodaMask.mnpt

    // Compound nuclei that accept codas
    case .ieHat, .bare(.ie): CodaMask.back
    case .uoHat, .bare(.uo), .uoDoubleHorn: CodaMask.back
    case .bare(.oa): CodaMask.all
    case .oaBreve: CodaMask.back
    case .bare(.oe): CodaMask.n | CodaMask.ng | CodaMask.t
    case .bare(.oo): CodaMask.c | CodaMask.n | CodaMask.ng
    case .uaHat: CodaMask.n | CodaMask.ng | CodaMask.t
    case .ueHat, .bare(.ue): CodaMask.c | CodaMask.ch | CodaMask.n | CodaMask.nh
    case .bare(.uy): CodaMask.c | CodaMask.ch | CodaMask.n | CodaMask.nh | CodaMask.p | CodaMask.t
    case .uyeHat, .bare(.uye): CodaMask.n | CodaMask.t
    case .yeHat, .bare(.ye): CodaMask.m | CodaMask.n | CodaMask.ng | CodaMask.p | CodaMask.t

    // Empty nucleus (onset-only intermediate state) does not fail vowel-coda check
    case .bare(.none): CodaMask.all

    // Complete diphthongs/triphthongs and invalid marked nuclei accept no coda
    default: CodaMask.none
    }
  }

  /// Nguyên âm ghép chưa hoàn chỉnh (thiếu dấu mũ/móc) không thể kết thúc âm tiết tiếng Việt.
  @inline(__always)
  private static func isIncompleteBare(_ marked: MarkedNucleus) -> Bool {
    switch marked {
    case .bare(.ie), .bare(.ye), .bare(.ue), .bare(.eu), .bare(.uu), .bare(.uo),
      .bare(.ieu), .bare(.yeu), .bare(.uoi), .bare(.uou), .bare(.uye), .bare(.uay):
      true
    default:
      false
    }
  }

  /// Nguyên âm có dấu phụ bắt buộc phải có phụ âm cuối (không tồn tại âm tiết mở).
  @inline(__always)
  private static func requiresCoda(_ marked: MarkedNucleus) -> Bool {
    switch marked {
    case .aBreve, .aHat, .oaBreve, .uaHat, .ieHat, .yeHat, .uoHat, .uoDoubleHorn, .uyeHat:
      true
    default:
      false
    }
  }

  // MARK: - Phương thức kiểm tra

  /// Kiểm tra âm tiết có cần recovery không (không hợp lệ tiếng Việt)
  public static func needsRecovery(
    _ thanhPhan: ThanhPhanTieng,
    dauMu: DauMu = .khongMu,
    dauThanh: DauThanh = .bang,
    mocCaHai: Bool = false
  ) -> Bool {
    let marked = MarkedNucleus.resolve(
      nucleus: thanhPhan.nucleus,
      dauMu: dauMu,
      mocCaHai: mocCaHai,
      hasCoda: thanhPhan.coda != .none
    )
    return needsRecovery(thanhPhan, markedNucleus: marked, dauThanh: dauThanh)
  }

  @inline(__always)
  private static func needsRecovery(
    _ thanhPhan: ThanhPhanTieng,
    markedNucleus: MarkedNucleus,
    dauThanh: DauThanh
  ) -> Bool {
    // Trường hợp 1: Có ký tự thừa (conLai) không khớp mẫu tiếng Việt
    if !thanhPhan.conLai.isEmpty {
      return true
    }

    // Trường hợp 2: Phụ âm đầu không đi với nguyên âm ("q" luôn đi với "u"; "c" không đứng
    // trước e, ê, i, y; "ng" không đứng trước e, ê, i; "gh", "ngh" chỉ đứng trước e, ê, i).
    // Không kiểm tra "k" vì có địa danh như Bắc Kạn, Kon Tum.
    if thanhPhan.nucleus != .none {
      switch thanhPhan.onset {
      case .q:
        return true
      case .c:
        if thanhPhan.nucleus.startsWithEOrIOrY { return true }
      case .ng:
        if thanhPhan.nucleus.startsWithEOrI { return true }
      case .gh, .ngh:
        if !thanhPhan.nucleus.startsWithEOrI { return true }
      default:
        break
      }
    }

    // Trường hợp 4: Nguyên âm sau khi đặt dấu mũ (đúng như người dùng sẽ thấy) phải tồn tại
    if markedNucleus == .invalid {
      return true
    }

    // Trường hợp 5: Kiểm tra kết hợp nguyên âm + phụ âm cuối
    if thanhPhan.coda != .none {
      // Phụ âm cuối tắc không mang thanh huyền, hỏi, ngã (text → tẽt là sai).
      // Thanh ngang vẫn hợp lệ vì đó là bước trung gian (tet → tết).
      if thanhPhan.coda.isStop,
        dauThanh == .huyen || dauThanh == .hoi || dauThanh == .nga
      {
        return true
      }

      if thanhPhan.nucleus != .none,
        (validCodaMask(for: markedNucleus) & thanhPhan.coda.bit) == 0
      {
        return true
      }
    }

    return false
  }

  /// Kiểm tra âm tiết hoàn chỉnh khi kết thúc từ (Space, Enter, Tab, dấu câu).
  public static func isValidFinalSyllable(_ state: TiengVietState) -> Bool {
    isValidFinalSyllable(
      state.thanhPhanTieng,
      dauMu: state.dauMu,
      dauThanh: state.dauThanh,
      mocCaHai: state.mocCaHai,
      allowForeignConsonants: state.config.allowForeignConsonants,
      gachD: state.gachD
    )
  }

  public static func isValidFinalSyllable(
    _ thanhPhan: ThanhPhanTieng,
    dauMu: DauMu = .khongMu,
    dauThanh: DauThanh = .bang,
    mocCaHai: Bool = false,
    allowForeignConsonants: Bool = false,
    gachD: Bool = false
  ) -> Bool {
    // 1. Phải có nguyên âm và vượt qua kiểm tra giữa từ (chỉ resolve MarkedNucleus một lần)
    guard thanhPhan.nucleus != .none else { return false }

    let hasCoda = thanhPhan.coda != .none
    let marked = MarkedNucleus.resolve(
      nucleus: thanhPhan.nucleus,
      dauMu: dauMu,
      mocCaHai: mocCaHai,
      hasCoda: hasCoda
    )
    if needsRecovery(thanhPhan, markedNucleus: marked, dauThanh: dauThanh) {
      return false
    }

    if !allowForeignConsonants && thanhPhan.onset.isForeign {
      return false
    }

    // 2. Nguyên âm ghép chưa hoàn chỉnh (thiếu dấu mũ/móc) không thể kết thúc âm tiết.
    // Ngoại lệ: `gièm`, `giẹp` (tách thành `g` + `ie` + phụ âm cuối).
    if isIncompleteBare(marked) {
      if !(marked == .bare(.ie) && thanhPhan.onset == .g && hasCoda) {
        return false
      }
    }

    // 3. Nguyên âm có dấu phụ bắt buộc phải có phụ âm cuối (không tồn tại âm tiết mở)
    if !hasCoda && requiresCoda(marked) {
      return false
    }

    // 4. Phụ âm cuối tắc (c, ch, p, t) bắt buộc phải mang thanh sắc hoặc nặng
    if thanhPhan.coda.isStop {
      if dauThanh != .sac && dauThanh != .nang {
        return false
      }
    }

    // 5. Vần đệm `oe` chỉ hợp lệ sau các phụ âm đầu có `oe` trong tiếng Việt
    if marked == .bare(.oe) && !thanhPhan.onset.isValidBeforeOe(gachD: gachD) {
      return false
    }

    return true
  }
}
