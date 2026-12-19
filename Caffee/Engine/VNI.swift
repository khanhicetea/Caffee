//
//  VNI.swift
//  Caffee
//
//  Created by KhanhIceTea on 17/02/2024.
//

import Foundation

/// VNI - Kiểu gõ tiếng Việt sử dụng phím số
public struct VNI: TypingMethod {

  public init() {}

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
      char == "9" && (chuCaiDau == "d" || chuCaiDau == "D")
    {
      return gachDResult(state, char: char)
    }

    // Xử lý các phím số dấu (chỉ khi đã có nguyên âm)
    if thanhPhan.nucleus != .none {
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
        if thanhPhan.nucleus.acceptsMu(.muUp) {
          return muResult(state, mu: .muUp, char: char)
        }

      // Phím 7: dấu móc (horn) cho u, o → ư, ơ
      case "7":
        if thanhPhan.nucleus.acceptsMu(.muMoc) {
          return hornResult(state, char: char)
        }

      // Phím 8: dấu trăng (breve) cho a → ă
      case "8":
        if thanhPhan.nucleus.acceptsMu(.muNgua) {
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
    state.pop()
  }
}
