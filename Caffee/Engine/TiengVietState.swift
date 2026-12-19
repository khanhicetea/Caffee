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
///
/// Sử dụng:
/// ```swift
/// let state = TiengVietState.empty
///   .push("t").push("o").push("i")  // "toi"
///   .withTone(.sac)                  // "tói"
///   .withMu(.muUp)                   // "tôi" → "tối"
/// ```
struct TiengVietState: Sendable {
  /// Chuỗi ký tự gốc chưa có dấu (đầu vào từ bàn phím)
  let chuKhongDau: [Character]
  /// Dấu thanh hiện tại (sắc, huyền, hỏi, ngã, nặng)
  let dauThanh: DauThanh
  /// Dấu mũ hiện tại (mũ, móc, trăng)
  let dauMu: DauMu
  /// Dấu móc đặt cho cả "u" lẫn "o" của nhóm "uo" kể cả khi chưa có phụ âm cuối: người gõ đã
  /// móc "u" trước khi gõ "o" (tuwo → tươ) hoặc móc lần nữa (uwow). Không có cờ này, "uo" mở chỉ
  /// móc "o" (thuở, huơ).
  let mocCaHai: Bool
  /// Đã bấm phím móc sau khi nguyên âm đã có "o" (phân biệt `tuwo` + `w` → `tươ` với `tuwow` + `w` → hủy).
  let hornAfterO: Bool
  /// Có gạch ngang chữ D không (d → đ)
  let gachD: Bool
  /// Đã hủy mũ "ô" để gõ vần "oo" (soóc, boóng, xoòng): khóa mũ "ô" trong từ này
  /// nhưng vẫn cho phép gõ tiếp phụ âm cuối và dấu thanh.
  let circumflexOLocked: Bool
  /// Phím ngay trước đó vừa xóa dấu thanh bằng phím xóa dấu (`z` Telex / `0` VNI).
  let justRemovedTone: Bool
  /// Phím ngay trước đó vừa tạo nguyên âm `ư` từ phím `w` đứng riêng trong Telex.
  let standaloneW: Bool
  /// Cấu hình engine áp dụng cho state này
  let config: EngineConfig
  /// Các thành phần âm tiết đã phân tích (parse một lần cho mỗi state)
  let thanhPhanTieng: ThanhPhanTieng

  /// State rỗng - điểm khởi đầu (cấu hình mặc định)
  static let empty = TiengVietState.empty(config: EngineConfig())

  /// State rỗng với cấu hình chỉ định
  static func empty(config: EngineConfig) -> TiengVietState {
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
  var transformed: String {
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
  var isBlank: Bool { chuKhongDau.isEmpty }

  /// Kiểm tra âm tiết có cần recovery không (không hợp lệ tiếng Việt)
  /// Khi true, nên dùng chuỗi gốc thay vì chuỗi đã biến đổi
  var needsRecovery: Bool {
    config.spellingCheck
      && TiengVietValidator.needsRecovery(
        thanhPhanTieng, dauMu: dauMu, dauThanh: dauThanh, mocCaHai: mocCaHai)
  }
}

// MARK: - State Mutations (trả về state mới)

extension TiengVietState {

  /// Thêm ký tự vào chuỗi đầu vào
  func push(_ letter: Character) -> TiengVietState {
    let newChuKhongDau = chuKhongDau + [letter]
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
  func pop() -> TiengVietState {
    guard !chuKhongDau.isEmpty else { return self }

    let newChuKhongDau = Array(chuKhongDau.dropLast())
    let newThanhPhan = TiengVietParser.parse(newChuKhongDau, config: config)

    // Reset dấu nếu không còn nguyên âm hoặc nguyên âm còn lại không còn mang dấu mũ cũ
    let conNguyenAm = !newThanhPhan.nguyenAm.isEmpty
    let poppedOnlyHornedO =
      dauMu == .muMoc && thanhPhanTieng.chuaNguyenAmUO && newThanhPhan.nguyenAm.count == 1
      && !mocCaHai && thanhPhanTieng.phuAmCuoi.isEmpty && thanhPhanTieng.nguyenAm.count == 2
    let newDauMu: DauMu
    if conNguyenAm, !poppedOnlyHornedO, let quyTac = TiengViet.QuyTacDatMu[dauMu],
      newThanhPhan.nguyenAm.contains(where: { quyTac[$0] != nil })
    {
      newDauMu = dauMu
    } else {
      newDauMu = .khongMu
    }
    let newMocCaHai =
      newDauMu == .muMoc && mocCaHai
      && newThanhPhan.nguyenAmChua1KyTu(mangKyTu: ["u", "U"])
    let newHornAfterO =
      newDauMu == .muMoc && hornAfterO
      && newThanhPhan.nguyenAmChua1KyTu(mangKyTu: ["o", "O"])
    let newGachD =
      gachD && newThanhPhan.phuAmDau.first.map { $0 == "d" || $0 == "D" } == true
    let newCircumflexOLocked =
      circumflexOLocked && String(newThanhPhan.nguyenAm).lowercased() == "oo"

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
  func withTone(_ tone: DauThanh) -> TiengVietState {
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
  func clearingTone() -> TiengVietState {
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
  /// - Parameters:
  ///   - mu: Dấu mũ cần đặt/hủy
  ///   - mocCaHai: Với dấu móc, có móc cả "u" lẫn "o" của nhóm "uo" không
  ///   - hornAfterO: Với dấu móc, phím móc có được bấm sau khi nguyên âm đã có "o" không
  func withMu(_ mu: DauMu, mocCaHai: Bool = false, hornAfterO: Bool = false) -> TiengVietState {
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
  func withMocCaHai(hornAfterO: Bool = true) -> TiengVietState {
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
  func withGachD() -> TiengVietState {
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
  func withDoubleO(_ char: Character) -> TiengVietState {
    let newChuKhongDau = chuKhongDau + [char]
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
  func withStandaloneW(_ char: Character) -> TiengVietState {
    let vowel: Character = char.isUppercase ? "U" : "u"
    let newChuKhongDau = chuKhongDau + [vowel]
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
  func cancellingStandaloneW(_ char: Character) -> TiengVietState {
    let literal: Character =
      chuKhongDau.last?.isUppercase == true && !char.isUppercase
      ? Character(char.uppercased())
      : char
    let newChuKhongDau = Array(chuKhongDau.dropLast()) + [literal]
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
