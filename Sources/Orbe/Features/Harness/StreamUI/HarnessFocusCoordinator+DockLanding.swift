import AppKit

/// 確認ドック（選択域と「その他」自由入力欄）への着地。
extension HarnessFocusCoordinator {
  func focusInquiryDock(in hostView: HarnessTabHostView?) {
    preferInquiryDock(otherInput: false)
    applyFocusIfOwned(dockFocusView, in: hostView)
  }

  func focusDockOther(in hostView: HarnessTabHostView?) {
    preferInquiryDock(otherInput: true)
    applyFocusIfOwned(dockOtherTextView, in: hostView)
  }

  /// 遅延マウントした確認ドックへ待機中のドック着地要求を反映する。
  func applyPendingDockFocusIfOwned(
    in hostView: HarnessTabHostView?,
    isLive: Bool,
    hasInquiries: Bool,
    isOtherInputAvailable: Bool
  ) {
    guard isLive, hasInquiries, preferredRegion == .inquiryDock else { return }
    if prefersOtherInput, !isOtherInputAvailable {
      prefersOtherInput = false
    }
    guard let target = resolveDockFocusTarget(isOtherInputAvailable: isOtherInputAvailable) else {
      return
    }
    applyFocusIfOwned(target, in: hostView)
  }

  /// 遅延マウントした「その他（自由入力）」欄へ待機中の着地要求を反映する。
  func applyPendingDockOtherFocusIfOwned(
    in hostView: HarnessTabHostView?,
    isLive: Bool,
    hasInquiries: Bool,
    isOtherInputAvailable: Bool
  ) {
    guard isLive, hasInquiries, preferredRegion == .inquiryDock,
      prefersOtherInput, isOtherInputAvailable,
      let other = dockOtherTextView, other.window != nil
    else { return }
    applyFocusIfOwned(other, in: hostView)
  }
}
