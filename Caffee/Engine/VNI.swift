//
//  VNI.swift
//  Caffee
//
//  Created by KhanhIceTea on 17/02/2024.
//

/// VNI - Kiểu gõ tiếng Việt sử dụng phím số
///
/// Bảng phím VNI:
/// ┌─────────────────────────────────────────────────────────┐
/// │ Phím số đặt dấu thanh (Tone marks):                     │
/// │   1 = sắc (´)  - ma1 → má                               │
/// │   2 = huyền (`) - ma2 → mà                              │
/// │   3 = hỏi (ˀ)  - ma3 → mả                               │
/// │   4 = ngã (~)  - ma4 → mã                               │
/// │   5 = nặng (.) - ma5 → mạ                               │
/// ├─────────────────────────────────────────────────────────┤
/// │ Phím số đặt dấu mũ (Diacritical marks):                 │
/// │   6 = mũ (^) cho a, e, o → â, ê, ô                      │
/// │       Ví dụ: a6 → â, e6 → ê, o6 → ô                     │
/// │   7 = móc (horn) cho u, o → ư, ơ                        │
/// │       Ví dụ: u7 → ư, o7 → ơ                             │
/// │   8 = trăng (breve) cho a → ă                           │
/// │       Ví dụ: a8 → ă                                     │
/// ├─────────────────────────────────────────────────────────┤
/// │ Phím đặc biệt:                                          │
/// │   9 = gạch ngang (stroke) cho d → đ                     │
/// │       Ví dụ: d9i → đi                                   │
/// └─────────────────────────────────────────────────────────┘
///
/// Quy tắc hủy dấu (gõ đúp):
/// - Gõ đúp phím số (11, 22, 33, 44, 55, 88) → hủy dấu, in số
/// - a66, o66, e66 → hủy dấu mũ, in số 6
/// - d99 → hủy gạch ngang, in số 9

import Foundation

struct VNI: TypingMethod {

  // MARK: - TypingMethod Protocol

  /// Xử lý ký tự nhập vào theo kiểu gõ VNI
  /// - Parameters:
  ///   - char: Ký tự vừa gõ
  ///   - state: Trạng thái TiengVietState hiện tại
  /// - Returns: Kết quả xử lý với ý định rõ ràng
  public func push(char: Character, state: TiengVietState) -> TypingMethodResult {
    let thanhPhan = state.thanhPhanTieng

    // Bỏ qua nếu từ có phần không hợp lệ (conLai)
    if !thanhPhan.conLai.isEmpty {
      return rawResult(state.push(char))
    }

    // Xử lý d9 → đ (phím 9 khi âm tiết bắt đầu bằng d)
    if let chuCaiDau = state.chuKhongDau.first,
      (char == "9") && (chuCaiDau == "d" || chuCaiDau == "D")
    {
      return gachDResult(state, char: char)
    }

    // Xử lý các phím số dấu (chỉ khi đã có nguyên âm)
    if !thanhPhan.nguyenAm.isEmpty {
      switch char {
      // Phím dấu thanh: 1=sắc, 2=huyền, 3=hỏi, 4=ngã, 5=nặng
      case "1":
        return toneResult(state, tone: .sac, char: char)
      case "2":
        return toneResult(state, tone: .huyen, char: char)
      case "3":
        return toneResult(state, tone: .hoi, char: char)
      case "4":
        return toneResult(state, tone: .nga, char: char)
      case "5":
        return toneResult(state, tone: .nang, char: char)

      // Phím 0: xóa dấu thanh (ma10 → ma, ma100 → ma0)
      case "0":
        if state.justRemovedTone {
          return .toggleToRaw(state.push(char))
        }
        if state.dauThanh != .bang {
          return .applyMark(state.clearingTone())
        }

      // Phím 6: dấu mũ (^) cho a, e, o → â, ê, ô
      case "6":
        if thanhPhan.nguyenAmChua1KyTu(mangKyTu: ["a", "A", "o", "O", "e", "E"]) {
          return muResult(state, mu: .muUp, char: char)
        }

      // Phím 7: dấu móc (horn) cho u, o → ư, ơ
      case "7":
        if thanhPhan.nguyenAmChua1KyTu(mangKyTu: ["u", "o", "U", "O"]) {
          return hornResult(state, char: char)
        }

      // Phím 8: dấu trăng (breve) cho a → ă
      case "8":
        if thanhPhan.nguyenAmChua1KyTu(mangKyTu: ["a", "A"]) {
          return muResult(state, mu: .muNgua, char: char)
        }

      default:
        break
      }
    }

    // Không áp dụng dấu, thêm ký tự như bình thường
    return rawResult(state.push(char))
  }

  /// Xóa ký tự cuối cùng
  public func pop(state: TiengVietState) -> TiengVietState {
    return state.pop()
  }
}
