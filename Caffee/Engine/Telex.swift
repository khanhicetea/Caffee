//
//  Telex.swift
//  Caffee
//
//  Created by KhanhIceTea on 17/02/2024.
//

import Foundation

/// Telex - Kiểu gõ tiếng Việt phổ biến nhất
public struct Telex: TypingMethod {

  public init() {}

  // MARK: - TypingMethod Protocol

  /// Xử lý ký tự nhập vào theo kiểu gõ Telex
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

    // Xử lý dd → đ (phím d khi âm tiết bắt đầu bằng d)
    if let chuCaiDau = state.chuKhongDau.first,
      (char == "d" || char == "D") && (chuCaiDau == "d" || chuCaiDau == "D")
    {
      return gachDResult(state, char: char)
    }

    // Phím w đứng riêng khi chưa có nguyên âm (w → ư, tw → tư, ngw → ngư, ddw → đư)
    if state.config.telexStandaloneW,
      char == "w" || char == "W",
      thanhPhan.nucleus == .none,
      thanhPhan.onset.canPrecedeStandaloneU
    {
      return .applyMark(state.withStandaloneW(char))
    }

    // Xử lý các phím dấu (chỉ khi đã có nguyên âm)
    if thanhPhan.nucleus != .none {
      switch char {
      // Phím dấu thanh: s=sắc, f=huyền, r=hỏi, x=ngã, j=nặng
      case "s", "S":
        return toneResult(state, tone: .sac, char: char)
      case "f", "F":
        return toneResult(state, tone: .huyen, char: char)
      case "r", "R":
        return toneResult(state, tone: .hoi, char: char)
      case "x", "X":
        return toneResult(state, tone: .nga, char: char)
      case "j", "J":
        return toneResult(state, tone: .nang, char: char)

      // Phím xóa dấu thanh: z (masz → ma, maszz → maz)
      case "z", "Z":
        if state.justRemovedTone {
          return .toggleToRaw(state.push(char))
        }
        if state.dauThanh != .bang {
          return .applyMark(state.clearingTone())
        }

      // Phím dấu mũ: aa=â, ee=ê, oo=ô (gõ đúp nguyên âm)
      case "a", "A":
        if thanhPhan.nucleus.containsA {
          return muResult(state, mu: .muUp, char: char)
        }

      case "e", "E":
        if thanhPhan.nucleus.containsE {
          return muResult(state, mu: .muUp, char: char)
        }

      case "o", "O":
        if state.circumflexOLocked {
          break
        }
        // "oe" + "o" and "oa" + "o" spell the triphthongs "oeo" / "oao" (ngoèo, ngoào),
        // not a circumflex.
        let isTriphthongO = thanhPhan.nucleus == .oe || thanhPhan.nucleus == .oa
        if !isTriphthongO && thanhPhan.nucleus.containsO {
          // Hủy mũ "ô" trên nguyên âm đơn "o" khi chưa có phụ âm cuối tạo vần "oo"
          // (sooo → soo, soóc, boóng, xoòng) mà không khóa phần còn lại của từ.
          if state.dauMu == .muUp,
            thanhPhan.nucleus == .o,
            thanhPhan.coda == .none
          {
            let newState = state.withDoubleO(char)
            return newState.needsRecovery ? .recover(newState) : .applyMark(newState)
          }
          return muResult(state, mu: .muUp, char: char)
        }

      // Phím w: dấu móc (ơ, ư) hoặc dấu trăng (ă) tùy nguyên âm
      case "w", "W":
        if thanhPhan.nucleus.containsU {
          // uw → ư (móc), uow → ươ
          return hornResult(state, char: char)
        } else if thanhPhan.nucleus.containsA {
          // aw → ă (trăng)
          return muResult(state, mu: .muNgua, char: char)
        } else if thanhPhan.nucleus.containsO {
          // ow → ơ (móc)
          return hornResult(state, char: char)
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
