import AppKit

/// 検索欄への着地と、検索欄の焦点の保護。
extension HarnessFocusCoordinator {
  var searchTextView: MessageTextView? { searchViews.preferred }

  func registerSearch(_ view: MessageTextView) {
    registerView(view, list: \.searchViews)
  }

  func unregisterSearch(_ view: MessageTextView) {
    unregisterView(view, list: \.searchViews, focus: .search)
  }

  /// 検索欄に焦点があるか、開いた検索欄への着地を待っているか。
  func holdsSearchFocus(in hostView: HarnessTabHostView?) -> Bool {
    guard !pendingSearchFocus else { return true }
    guard let hostView, let window = hostView.window else { return activeFocus == .search }
    return classifyResponder(window.firstResponder, in: hostView) == .search
  }

  /// 検索欄へ焦点を移して全選択する。未マウントなら、マウント時の `applyPendingSearchFocusIfOwned` を待つ。
  func requestSearchFocus(in hostView: HarnessTabHostView?) {
    pendingSearchFocus = true
    applyPendingSearchFocusIfOwned(in: hostView)
  }

  func applyPendingSearchFocusIfOwned(in hostView: HarnessTabHostView?) {
    guard pendingSearchFocus, let field = searchTextView, field.window != nil,
      hostView?.ownsKeyRouting == true
    else { return }
    applyFocusIfOwned(field, in: hostView)
    field.selectAll(nil)
  }

  /// 検索バーを外す前に、検索欄の焦点をホストへ同期退避して `ownsKeyRouting` を保つ。検索欄が焦点を持っていたら真。
  func releaseSearchFocus(in hostView: HarnessTabHostView?) -> Bool {
    let held = holdsSearchFocus(in: hostView)
    pendingSearchFocus = false
    guard held, let hostView, hostView.ownsKeyRouting, let window = hostView.window,
      classifyResponder(window.firstResponder, in: hostView) == .search
    else { return held }
    evacuateResponder(to: hostView, fallback: hostView, in: window)
    return true
  }
}
