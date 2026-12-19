//
//  TiengVietTransformer.swift
//  Caffee
//
//  Hàm thuần biến đổi âm tiết tiếng Việt (Pure transformation functions)
//

import Foundation

/// TiengVietTransformer - Hàm thuần biến đổi
///
/// Chuyển đổi ThanhPhanTieng thành chuỗi tiếng Việt có dấu
/// Quy trình: Gạch D → Dấu mũ → Dấu thanh → Ghép chuỗi
public enum TiengVietTransformer {

  // MARK: - API chính

  /// Biến đổi các thành phần âm tiết thành chuỗi tiếng Việt có dấu
  /// - Parameters:
  ///   - thanhPhanTieng: Các thành phần âm tiết đã phân tích
  ///   - dauThanh: Dấu thanh cần đặt (sắc, huyền, hỏi, ngã, nặng)
  ///   - dauMu: Dấu mũ cần đặt (mũ, móc, trăng)
  ///   - gachD: Có gạch ngang chữ D không (d → đ)
  ///   - mocCaHai: Móc cả "u" lẫn "o" của nhóm "uo" kể cả khi chưa có phụ âm cuối
  ///   - tonePlacement: Vị trí dấu thanh trên oa/oe/uy (hòa hay hoà)
  /// - Returns: Chuỗi tiếng Việt đã biến đổi với dấu
  public static func transform(
    thanhPhanTieng: ThanhPhanTieng,
    dauThanh: DauThanh,
    dauMu: DauMu,
    gachD: Bool,
    mocCaHai: Bool = false,
    tonePlacement: TonePlacement = .firstVowel
  ) -> String {
    // Kiểm tra chuỗi rỗng
    let totalCount =
      thanhPhanTieng.phuAmDau.count + thanhPhanTieng.nguyenAm.count
      + thanhPhanTieng.phuAmCuoi.count + thanhPhanTieng.conLai.count
    if totalCount == 0 {
      return ""
    }

    // Clone để không thay đổi bản gốc
    var tieng = thanhPhanTieng
    let countNguyenAm = tieng.nguyenAm.count

    // Bước 1: Áp dụng gạch ngang D (d → đ)
    apDungGachD(vaoTieng: &tieng, gachD: gachD)

    // Bước 2: Áp dụng dấu mũ
    apDungDauMu(vaoTieng: &tieng, dauMu: dauMu, mocCaHai: mocCaHai)

    // Bước 3: Áp dụng dấu thanh
    apDungDauThanh(
      vaoTieng: &tieng, dauThanh: dauThanh, soNguyenAm: countNguyenAm, tonePlacement: tonePlacement)

    // Ghép trực tiếp vào String không qua các mảng trung gian
    var output = String()
    output.reserveCapacity(totalCount)
    output.append(contentsOf: tieng.phuAmDau)
    output.append(contentsOf: tieng.nguyenAm)
    output.append(contentsOf: tieng.phuAmCuoi)
    output.append(contentsOf: tieng.conLai)
    return output
  }

  // MARK: - Áp dụng gạch ngang D

  /// Chuyển d → đ nếu có cờ gachD
  private static func apDungGachD(vaoTieng tieng: inout ThanhPhanTieng, gachD: Bool) {
    if gachD,
      let kyTuPhuAmDau = tieng.phuAmDau.first,
      let kyTuMoi = TiengViet.applyGachD(to: kyTuPhuAmDau)
    {
      tieng.phuAmDau[0] = kyTuMoi
    }
  }

  // MARK: - Áp dụng dấu mũ

  /// Áp dụng dấu mũ (^, móc, trăng) vào nguyên âm theo quy tắc
  ///
  /// Quy tắc đặt dấu mũ:
  /// - Trường hợp đặc biệt "uo" + dấu móc → "ươ" (cả 2 nguyên âm đều có dấu)
  /// - Có 3 nguyên âm hoặc 2 nguyên âm + phụ âm cuối: đặt ở nguyên âm thứ 2
  /// - Còn lại: đặt ở nguyên âm đầu tiên có thể nhận dấu
  public static func apDungDauMu(
    vaoTieng tieng: inout ThanhPhanTieng,
    dauMu: DauMu,
    mocCaHai: Bool
  ) {
    guard dauMu != .khongMu else { return }
    let soNguyenAm = tieng.nguyenAm.count

    func thuDatDauMu(_ idx: Int) -> Bool {
      if let kyTuMoi = TiengViet.applyMu(dauMu, to: tieng.nguyenAm[idx]) {
        tieng.nguyenAm[idx] = kyTuMoi
        tieng.viTriDauMu = idx
        return true
      }
      return false
    }

    let datDauMocUO = (dauMu == .muMoc) && tieng.chuaNguyenAmUO

    // Trường hợp đặc biệt: "uo" + dấu móc → "ươ"
    if datDauMocUO && thuDatDauMu(1) {
      if soNguyenAm == 3 || !tieng.phuAmCuoi.isEmpty || mocCaHai,
        let dauU = TiengViet.applyMu(dauMu, to: tieng.nguyenAm[0])
      {
        tieng.nguyenAm[0] = dauU
      }
    } else if (soNguyenAm == 3 || (soNguyenAm == 2 && !tieng.phuAmCuoi.isEmpty))
      && thuDatDauMu(1)
    {
      // Đặt ở nguyên âm thứ 2 thành công
    } else {
      for i in 0..<soNguyenAm {
        if thuDatDauMu(i) { break }
      }
    }
  }

  // MARK: - Áp dụng dấu thanh

  /// Áp dụng dấu thanh (sắc, huyền, hỏi, ngã, nặng) vào nguyên âm theo quy tắc
  ///
  /// Quy tắc đặt dấu thanh:
  /// - Ưu tiên 1: Đặt trên nguyên âm đã có dấu mũ (nếu có)
  /// - Ưu tiên 2: Có 3 nguyên âm hoặc 2 nguyên âm + phụ âm cuối → đặt ở nguyên âm thứ 2
  /// - Ưu tiên 3: Kiểu `.secondVowel` trên `oa`/`oe`/`uy` mở → đặt ở nguyên âm thứ 2
  /// - Còn lại: Đặt ở nguyên âm đầu tiên có thể nhận dấu
  private static func apDungDauThanh(
    vaoTieng tieng: inout ThanhPhanTieng,
    dauThanh: DauThanh,
    soNguyenAm: Int,
    tonePlacement: TonePlacement
  ) {
    guard dauThanh != .bang else { return }

    func thuDatDauThanh(_ idx: Int) -> Bool {
      if let kyTuMoi = TiengViet.applyTone(dauThanh, to: tieng.nguyenAm[idx]) {
        tieng.nguyenAm[idx] = kyTuMoi
        return true
      }
      return false
    }

    // Ưu tiên 1: Đặt trên nguyên âm đã có dấu mũ
    if tieng.viTriDauMu > -1 && thuDatDauThanh(tieng.viTriDauMu) {
      return
    }

    // Ưu tiên 2: Có 3 nguyên âm hoặc 2 nguyên âm + phụ âm cuối → đặt ở nguyên âm thứ 2
    if (soNguyenAm == 3 || (soNguyenAm == 2 && !tieng.phuAmCuoi.isEmpty))
      && thuDatDauThanh(1)
    {
      return
    }

    // Kiểu "hoà, thuỷ, khoẻ": cặp oa/oe/uy không có phụ âm cuối đặt dấu ở nguyên âm sau
    if tonePlacement == .secondVowel, soNguyenAm == 2, tieng.phuAmCuoi.isEmpty,
      tieng.nucleus.isOpenGlidePair,
      thuDatDauThanh(1)
    {
      return
    }

    // Tìm nguyên âm đầu tiên có thể nhận dấu
    for i in 0..<soNguyenAm {
      if thuDatDauThanh(i) { break }
    }
  }
}
