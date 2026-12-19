//
//  TypingMethod.swift
//  Caffee
//
//  Created by KhanhIceTea on 27/02/2024.
//

import Foundation

/// TypingMethods - Các kiểu gõ tiếng Việt được hỗ trợ
public enum TypingMethods: String, CaseIterable, Sendable {
  case telex = "Telex"
  case vni = "VNI"
}

/// TypingMethod - Protocol cho các phương thức gõ tiếng Việt
///
/// Mỗi phương thức gõ (Telex, VNI) cần triển khai protocol này
/// để xử lý ký tự nhập vào và cập nhật trạng thái.
public protocol TypingMethod: Sendable {
  /// Xử lý ký tự nhập vào - trả về ý định rõ ràng để WordBuffer phản ứng.
  /// - Parameters:
  ///   - char: Ký tự vừa gõ
  ///   - state: Trạng thái hiện tại
  func push(char: Character, state: TiengVietState) -> TypingMethodResult

  /// Xóa ký tự cuối cùng - trả về state mới
  func pop(state: TiengVietState) -> TiengVietState
}

extension TypingMethod {
  /// Thêm ký tự như bình thường (không áp dụng dấu).
  public func rawResult(_ newState: TiengVietState) -> TypingMethodResult {
    newState.needsRecovery ? .recover(newState) : .insertRaw(newState)
  }

  /// Áp dụng hoặc hủy dấu thanh; bấm lại phím dấu đang có (liền kề hay cách quãng) sẽ hủy dấu và in phím thô.
  public func toneResult(
    _ state: TiengVietState,
    tone: DauThanh,
    char: Character
  ) -> TypingMethodResult {
    if state.dauThanh == tone {
      return .toggleToRaw(state.withTone(tone).push(char))
    }
    let newState = state.withTone(tone)
    return newState.needsRecovery ? .recover(newState) : .applyMark(newState)
  }

  /// Áp dụng hoặc hủy dấu mũ/trăng; bấm lại phím dấu đang có sẽ hủy dấu và in phím thô.
  public func muResult(
    _ state: TiengVietState,
    mu: DauMu,
    char: Character
  ) -> TypingMethodResult {
    if state.dauMu == mu {
      return .toggleToRaw(state.withMu(mu).push(char))
    }
    let newState = state.withMu(mu)
    return newState.needsRecovery ? .recover(newState) : .applyMark(newState)
  }

  /// Áp dụng hoặc hủy gạch ngang D (d ↔ đ); bấm lại khi đã có đ sẽ hủy đ và in phím thô.
  public func gachDResult(_ state: TiengVietState, char: Character) -> TypingMethodResult {
    if state.gachD {
      return .toggleToRaw(state.withGachD().push(char))
    }
    let newState = state.withGachD()
    return newState.needsRecovery ? .recover(newState) : .applyMark(newState)
  }

  /// Dấu móc (ư, ơ). Móc "u" trước khi gõ "o" sẽ móc cả hai (tuwo → tươ); gõ phím móc thêm một lần
  /// trên "uo" chưa móc sau "o" (uwow, u7o7) giữ cả hai dấu móc thay vì hủy. Bấm lại sau đó sẽ hủy.
  public func hornResult(_ state: TiengVietState, char: Character) -> TypingMethodResult {
    let thanhPhan = state.thanhPhanTieng
    if state.standaloneW {
      return .toggleToRaw(state.cancellingStandaloneW(char))
    }
    if thanhPhan.chuaNguyenAmUO, state.dauMu == .muMoc, !state.hornAfterO {
      let newState = state.withMocCaHai(hornAfterO: true)
      return newState.needsRecovery ? .recover(newState) : .applyMark(newState)
    }
    if state.dauMu == .muMoc {
      return .toggleToRaw(state.withMu(.muMoc).push(char))
    }
    let hasO = thanhPhan.nucleus.containsO
    let newState = state.withMu(.muMoc, mocCaHai: !hasO, hornAfterO: hasO)
    return newState.needsRecovery ? .recover(newState) : .applyMark(newState)
  }
}

/// Kết quả xử lý của engine cho một phím vừa nhập.
public enum TypingMethodResult: Sendable {
  case insertRaw(TiengVietState)
  case applyMark(TiengVietState)
  case toggleToRaw(TiengVietState)
  case recover(TiengVietState)
}
