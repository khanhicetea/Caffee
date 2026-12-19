//
//  TiengVietState.swift
//  Caffee
//
//  Trạng thái bất biến của âm tiết tiếng Việt (Immutable state)
//

import Foundation

/// TiengVietState - Container trạng thái bất biến
///
/// Mọi thay đổi trạng thái đều trả về instance mới, đảm bảo tính nhất quán
/// và dễ debug (có thể so sánh state trước/sau).
public struct TiengVietState: Sendable {
  /// Chuỗi ký tự gốc chưa có dấu (đầu vào từ bàn phím)
  public let chuKhongDau: [Character]
  /// Dấu thanh hiện tại (sắc, huyền, hỏi, ngã, nặng)
  public let dauThanh: DauThanh
  /// Dấu mũ hiện tại (mũ, móc, trăng)
  public let dauMu: DauMu
  /// Dấu móc đặt cho cả "u" lẫn "o" của nhóm "uo" kể cả khi chưa có phụ âm cuối: người gõ đã
  /// móc "u" trước khi gõ "o" (tuwo → tươ) hoặc móc lần nữa (uwow). Không có cờ này, "uo" mở chỉ
  /// móc "o" (thuở, huơ).
  public let mocCaHai: Bool
  /// Đã bấm phím móc sau khi nguyên âm đã có "o" (phân biệt `tuwo` + `w` → `tươ` với `tuwow` + `w` → hủy).
  public let hornAfterO: Bool
  /// Có gạch ngang chữ D không (d → đ)
  public let gachD: Bool
  /// Đã hủy mũ "ô" để gõ vần "oo" (soóc, boóng, xoòng): khóa mũ "ô" trong từ này
  /// nhưng vẫn cho phép gõ tiếp phụ âm cuối và dấu thanh.
  public let circumflexOLocked: Bool
  /// Phím ngay trước đó vừa xóa dấu thanh bằng phím xóa dấu (`z` Telex / `0` VNI).
  public let justRemovedTone: Bool
  /// Phím ngay trước đó vừa tạo nguyên âm `ư` từ phím `w` đứng riêng trong Telex.
  public let standaloneW: Bool
  /// Cấu hình engine áp dụng cho state này
  public let config: EngineConfig
  /// Các thành phần âm tiết đã phân tích (parse một lần cho mỗi state)
  public let thanhPhanTieng: ThanhPhanTieng

  /// State rỗng - điểm khởi đầu (cấu hình mặc định)
  public static let empty = TiengVietState.empty(config: EngineConfig())

  /// State rỗng với cấu hình chỉ định
  public static func empty(config: EngineConfig) -> TiengVietState {
    TiengVietState(
      chuKhongDau: [],
      dauThanh: .bang,
      dauMu: .khongMu,
      mocCaHai: false,
      hornAfterO: false,
      gachD: false,
      circumflexOLocked: false,
      justRemovedTone: false,
      standaloneW: false,
      config: config,
      thanhPhanTieng: ThanhPhanTieng()
    )
  }

  /// Tạo state từ mảng ký tự gốc không dấu trong một lần parse duy nhất ($O(N)$).
  public static func raw(_ chars: [Character], config: EngineConfig = EngineConfig())
    -> TiengVietState
  {
    guard !chars.isEmpty else { return .empty(config: config) }
    return TiengVietState(
      chuKhongDau: chars,
      dauThanh: .bang,
      dauMu: .khongMu,
      mocCaHai: false,
      hornAfterO: false,
      gachD: false,
      circumflexOLocked: false,
      justRemovedTone: false,
      standaloneW: false,
      config: config,
      thanhPhanTieng: TiengVietParser.parse(chars, config: config)
    )
  }

  private init(
    chuKhongDau: [Character],
    dauThanh: DauThanh,
    dauMu: DauMu,
    mocCaHai: Bool,
    hornAfterO: Bool,
    gachD: Bool,
    circumflexOLocked: Bool,
    justRemovedTone: Bool,
    standaloneW: Bool,
    config: EngineConfig,
    thanhPhanTieng: ThanhPhanTieng
  ) {
    self.chuKhongDau = chuKhongDau
    self.dauThanh = dauThanh
    self.dauMu = dauMu
    self.mocCaHai = mocCaHai
    self.hornAfterO = hornAfterO
    self.gachD = gachD
    self.circumflexOLocked = circumflexOLocked
    self.justRemovedTone = justRemovedTone
    self.standaloneW = standaloneW
    self.config = config
    self.thanhPhanTieng = thanhPhanTieng
  }

  // MARK: - Computed Properties

  /// Chuỗi đã biến đổi với dấu tiếng Việt
  public var transformed: String {
    if isBlank { return "" }
    return TiengVietTransformer.transform(
      thanhPhanTieng: thanhPhanTieng,
      dauThanh: dauThanh,
      dauMu: dauMu,
      gachD: gachD,
      mocCaHai: mocCaHai,
      tonePlacement: config.tonePlacement
    )
  }

  /// Kiểm tra state có rỗng không
  public var isBlank: Bool { chuKhongDau.isEmpty }

  /// Kiểm tra âm tiết có cần recovery không (không hợp lệ tiếng Việt)
  /// Khi true, nên dùng chuỗi gốc thay vì chuỗi đã biến đổi
  public var needsRecovery: Bool {
    config.spellingCheck
      && TiengVietValidator.needsRecovery(
        thanhPhanTieng, dauMu: dauMu, dauThanh: dauThanh, mocCaHai: mocCaHai)
  }
}

// MARK: - State Mutations (trả về state mới)

extension TiengVietState {

  /// Thêm ký tự vào chuỗi đầu vào
  public func push(_ letter: Character) -> TiengVietState {
    var newChuKhongDau = chuKhongDau
    newChuKhongDau.append(letter)
    return TiengVietState(
      chuKhongDau: newChuKhongDau,
      dauThanh: dauThanh,
      dauMu: dauMu,
      mocCaHai: mocCaHai,
      hornAfterO: hornAfterO,
      gachD: gachD,
      circumflexOLocked: circumflexOLocked,
      justRemovedTone: false,
      standaloneW: false,
      config: config,
      thanhPhanTieng: TiengVietParser.parse(newChuKhongDau, config: config)
    )
  }

  /// Xóa ký tự cuối cùng
  public func pop() -> TiengVietState {
    guard !chuKhongDau.isEmpty else { return self }

    var newChuKhongDau = chuKhongDau
    newChuKhongDau.removeLast()
    let newThanhPhan = TiengVietParser.parse(newChuKhongDau, config: config)

    // Reset dấu nếu không còn nguyên âm hoặc nguyên âm còn lại không còn mang dấu mũ cũ
    let conNguyenAm = newThanhPhan.nucleus != .none
    let poppedOnlyHornedO =
      dauMu == .muMoc && thanhPhanTieng.chuaNguyenAmUO && newThanhPhan.nguyenAm.count == 1
      && !mocCaHai && thanhPhanTieng.coda == .none && thanhPhanTieng.nguyenAm.count == 2
    let newDauMu: DauMu
    if conNguyenAm, !poppedOnlyHornedO, newThanhPhan.nucleus.acceptsMu(dauMu) {
      newDauMu = dauMu
    } else {
      newDauMu = .khongMu
    }
    let newMocCaHai = newDauMu == .muMoc && mocCaHai && newThanhPhan.nucleus.containsU
    let newHornAfterO = newDauMu == .muMoc && hornAfterO && newThanhPhan.nucleus.containsO
    let newGachD = gachD && newThanhPhan.onset == .d
    let newCircumflexOLocked = circumflexOLocked && newThanhPhan.nucleus == .oo

    return TiengVietState(
      chuKhongDau: newChuKhongDau,
      dauThanh: conNguyenAm ? dauThanh : .bang,
      dauMu: newDauMu,
      mocCaHai: newMocCaHai,
      hornAfterO: newHornAfterO,
      gachD: newGachD,
      circumflexOLocked: newCircumflexOLocked,
      justRemovedTone: false,
      standaloneW: false,
      config: config,
      thanhPhanTieng: newThanhPhan
    )
  }

  /// Đặt/xóa dấu thanh (toggle: gõ cùng dấu 2 lần sẽ xóa)
  public func withTone(_ tone: DauThanh) -> TiengVietState {
    TiengVietState(
      chuKhongDau: chuKhongDau,
      dauThanh: dauThanh == tone ? .bang : tone,
      dauMu: dauMu,
      mocCaHai: mocCaHai,
      hornAfterO: hornAfterO,
      gachD: gachD,
      circumflexOLocked: circumflexOLocked,
      justRemovedTone: false,
      standaloneW: false,
      config: config,
      thanhPhanTieng: thanhPhanTieng
    )
  }

  /// Xóa dấu thanh bằng phím xóa dấu (`z` Telex / `0` VNI), giữ nguyên các dấu khác.
  public func clearingTone() -> TiengVietState {
    TiengVietState(
      chuKhongDau: chuKhongDau,
      dauThanh: .bang,
      dauMu: dauMu,
      mocCaHai: mocCaHai,
      hornAfterO: hornAfterO,
      gachD: gachD,
      circumflexOLocked: circumflexOLocked,
      justRemovedTone: true,
      standaloneW: false,
      config: config,
      thanhPhanTieng: thanhPhanTieng
    )
  }

  /// Đặt/xóa dấu mũ (toggle: gõ cùng dấu 2 lần sẽ xóa)
  public func withMu(_ mu: DauMu, mocCaHai: Bool = false, hornAfterO: Bool = false)
    -> TiengVietState
  {
    let newDauMu: DauMu = dauMu == mu ? .khongMu : mu
    return TiengVietState(
      chuKhongDau: chuKhongDau,
      dauThanh: dauThanh,
      dauMu: newDauMu,
      mocCaHai: newDauMu == .muMoc && mocCaHai,
      hornAfterO: newDauMu == .muMoc && hornAfterO,
      gachD: gachD,
      circumflexOLocked: circumflexOLocked,
      justRemovedTone: false,
      standaloneW: false,
      config: config,
      thanhPhanTieng: thanhPhanTieng
    )
  }

  /// Giữ dấu móc và móc cả "u" lẫn "o" (phím móc gõ lần nữa trên "uo": uwow, u7o7)
  public func withMocCaHai(hornAfterO: Bool = true) -> TiengVietState {
    TiengVietState(
      chuKhongDau: chuKhongDau,
      dauThanh: dauThanh,
      dauMu: .muMoc,
      mocCaHai: true,
      hornAfterO: hornAfterO,
      gachD: gachD,
      circumflexOLocked: circumflexOLocked,
      justRemovedTone: false,
      standaloneW: false,
      config: config,
      thanhPhanTieng: thanhPhanTieng
    )
  }

  /// Toggle gạch ngang D (d ↔ đ)
  public func withGachD() -> TiengVietState {
    TiengVietState(
      chuKhongDau: chuKhongDau,
      dauThanh: dauThanh,
      dauMu: dauMu,
      mocCaHai: mocCaHai,
      hornAfterO: hornAfterO,
      gachD: !gachD,
      circumflexOLocked: circumflexOLocked,
      justRemovedTone: false,
      standaloneW: false,
      config: config,
      thanhPhanTieng: thanhPhanTieng
    )
  }

  /// Hủy mũ "ô" và ghép thêm "o" để tạo vần "oo" (sooo → soo, booongs → boóng, soóc, xoòng).
  public func withDoubleO(_ char: Character) -> TiengVietState {
    var newChuKhongDau = chuKhongDau
    newChuKhongDau.append(char)
    return TiengVietState(
      chuKhongDau: newChuKhongDau,
      dauThanh: dauThanh,
      dauMu: .khongMu,
      mocCaHai: false,
      hornAfterO: false,
      gachD: gachD,
      circumflexOLocked: true,
      justRemovedTone: false,
      standaloneW: false,
      config: config,
      thanhPhanTieng: TiengVietParser.parse(newChuKhongDau, config: config)
    )
  }

  /// Chèn nguyên âm `ư`/`Ư` từ phím `w`/`W` đứng riêng trong Telex.
  public func withStandaloneW(_ char: Character) -> TiengVietState {
    let vowel: Character = char.isUppercase ? "U" : "u"
    var newChuKhongDau = chuKhongDau
    newChuKhongDau.append(vowel)
    return TiengVietState(
      chuKhongDau: newChuKhongDau,
      dauThanh: dauThanh,
      dauMu: .muMoc,
      mocCaHai: true,
      hornAfterO: false,
      gachD: gachD,
      circumflexOLocked: circumflexOLocked,
      justRemovedTone: false,
      standaloneW: true,
      config: config,
      thanhPhanTieng: TiengVietParser.parse(newChuKhongDau, config: config)
    )
  }

  /// Hủy nguyên âm `ư` vừa tạo bởi `w` đứng riêng và thay bằng ký tự `w`/`W` nguyên bản.
  public func cancellingStandaloneW(_ char: Character) -> TiengVietState {
    let literal: Character =
      chuKhongDau.last?.isUppercase == true && !char.isUppercase
      ? Character(char.uppercased())
      : char
    var newChuKhongDau = chuKhongDau
    if !newChuKhongDau.isEmpty {
      newChuKhongDau.removeLast()
    }
    newChuKhongDau.append(literal)
    return TiengVietState(
      chuKhongDau: newChuKhongDau,
      dauThanh: dauThanh,
      dauMu: .khongMu,
      mocCaHai: false,
      hornAfterO: false,
      gachD: gachD,
      circumflexOLocked: circumflexOLocked,
      justRemovedTone: false,
      standaloneW: false,
      config: config,
      thanhPhanTieng: TiengVietParser.parse(newChuKhongDau, config: config)
    )
  }
}
