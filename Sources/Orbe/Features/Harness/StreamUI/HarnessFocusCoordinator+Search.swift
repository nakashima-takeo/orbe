import AppKit

extension HarnessFocusCoordinator {
  var searchTextView: MessageTextView? { searchViews.preferred }

  func registerSearch(_ view: MessageTextView) {
    registerView(view, list: \.searchViews)
  }

  func unregisterSearch(_ view: MessageTextView) {
    unregisterView(view, list: \.searchViews, focus: .search)
  }

  func holdsSearchFocus(in hostView: HarnessTabHostView?) -> Bool {
    guard !pendingSearchFocus else { return true }
    guard let hostView, let window = hostView.window else { return activeFocus == .search }
    return classifyResponder(window.firstResponder, in: hostView) == .search
  }

  func requestSearchFocus(in hostView: HarnessTabHostView?) {
    pendingSearchFocus = true
    guard let field = searchTextView, field.window != nil else {
      applyFocusIfOwned(hostView, in: hostView)
      return
    }
    applyPendingSearchFocusIfOwned(in: hostView)
  }

  func applyPendingSearchFocusIfOwned(in hostView: HarnessTabHostView?) {
    guard pendingSearchFocus, let field = searchTextView, field.window != nil,
      hostView?.ownsKeyRouting == true
    else { return }
    applyFocusIfOwned(field, in: hostView)
    guard field.window?.firstResponder === field else { return }
    pendingSearchFocus = false
    field.selectAll(nil)
  }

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
