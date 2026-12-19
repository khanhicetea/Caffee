//
//  Telex.swift
//  Caffee
//
//  Created by KhanhIceTea on 17/02/2024.
//

/// Telex - Kiểu gõ tiếng Việt phổ biến nhất
///
/// Bảng phím Telex:
/// ┌─────────────────────────────────────────────────────────┐
/// │ Phím dấu thanh (Tone marks):                            │
/// │   s = sắc (´)  - má                                     │
/// │   f = huyền (`) - mà                                    │
/// │   r = hỏi (ˀ)  - mả                                     │
/// │   x = ngã (~)  - mã                                     │
/// │   j = nặng (.) - mạ                                     │
/// ├─────────────────────────────────────────────────────────┤
/// │ Phím dấu mũ (Diacritical marks):                        │
/// │   aa = â (mũ)         - cân                             │
/// │   ee = ê (mũ)         - bên                             │
/// │   oo = ô (mũ)         - tôi                             │
/// │   aw = ă (trăng)      - ăn                              │
/// │   ow = ơ (móc)        - ơi                              │
/// │   uw = ư (móc)        - ưa                              │
/// │   w  = ơ/ư tùy ngữ cảnh - tươi = tuowi                  │
/// ├─────────────────────────────────────────────────────────┤
/// │ Phím đặc biệt:                                          │
/// │   dd = đ (gạch ngang) - đi                              │
/// └─────────────────────────────────────────────────────────┘
///
/// Quy tắc hủy dấu (gõ đúp):
/// - Gõ đúp phím dấu thanh (ss, ff, rr, xx, jj) → hủy dấu, in ký tự gốc
/// - Gõ đúp nguyên âm sau khi đã có (aaa, ooo, eee) → in nguyên âm thường
/// - Gõ ww → hủy dấu móc/trăng

import Foundation

struct Telex: TypingMethod {

  /// Các phụ âm đầu không thể đứng trước nguyên âm `ư` khi gõ `w` đứng riêng.
  private static let invalidOnsetsBeforeStandaloneU: Set<String> = [
    "q", "qu", "gh", "ngh", "z", "w", "j", "f",
  ]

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
      thanhPhan.nguyenAm.isEmpty,
      Self.canPrecedeStandaloneU(phuAmDau: thanhPhan.phuAmDau)
    {
      return .applyMark(state.withStandaloneW(char))
    }

    // Xử lý các phím dấu (chỉ khi đã có nguyên âm)
    if !thanhPhan.nguyenAm.isEmpty {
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
      case "a", "o", "e", "A", "O", "E":
        let lowerChar = char.lowercased()
        if lowerChar == "o" && state.circumflexOLocked {
          break
        }
        // "oe" + "o" and "oa" + "o" spell the triphthongs "oeo" / "oao" (ngoèo, ngoào),
        // not a circumflex.
        let lowerVowel = String(thanhPhan.nguyenAm).lowercased()
        let isTriphthongO = (lowerVowel == "oe" || lowerVowel == "oa") && lowerChar == "o"
        let hoaThuong = [Character(lowerChar), Character(char.uppercased())]
        if !isTriphthongO && thanhPhan.nguyenAmChua1KyTu(mangKyTu: hoaThuong) {
          // Hủy mũ "ô" trên nguyên âm đơn "o" khi chưa có phụ âm cuối tạo vần "oo"
          // (sooo → soo, soóc, boóng, xoòng) mà không khóa phần còn lại của từ.
          if lowerChar == "o",
            state.dauMu == .muUp,
            lowerVowel == "o",
            thanhPhan.phuAmCuoi.isEmpty
          {
            let newState = state.withDoubleO(char)
            return newState.needsRecovery ? .recover(newState) : .applyMark(newState)
          }
          return muResult(state, mu: .muUp, char: char)
        }

      // Phím w: dấu móc (ơ, ư) hoặc dấu trăng (ă) tùy nguyên âm
      case "w", "W":
        if thanhPhan.nguyenAmChua1KyTu(mangKyTu: ["u", "U"]) {
          // uw → ư (móc), uow → ươ
          return hornResult(state, char: char)
        } else if thanhPhan.nguyenAmChua1KyTu(mangKyTu: ["a", "A"]) {
          // aw → ă (trăng)
          return muResult(state, mu: .muNgua, char: char)
        } else if thanhPhan.nguyenAmChua1KyTu(mangKyTu: ["o", "O"]) {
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

  private static func canPrecedeStandaloneU(phuAmDau: [Character]) -> Bool {
    if phuAmDau.isEmpty { return true }
    return !invalidOnsetsBeforeStandaloneU.contains(String(phuAmDau).lowercased())
  }
}
