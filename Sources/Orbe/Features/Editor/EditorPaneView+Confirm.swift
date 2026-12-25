import AppKit

extension EditorPaneView {
  func wireConfirm() {
    confirm.onShow = { [weak self] in self?.confirmDidShow() }
    confirm.onClose = { [weak self] dismissal in self?.confirmDidClose(dismissal) }
  }

  func confirmRoot() -> EditorConfirmRoot {
    EditorConfirmRoot(
      confirm: confirm, localization: localization,
      translucency: translucency ?? ChromeTranslucency())
  }

  var focusIsInConfirm: Bool {
    guard let responder = window?.firstResponder as? NSView else { return false }
    return responder.isDescendant(of: confirmHost)
  }

  private func confirmDidShow() {
    clearHoveredLink()
    let place = popup.isOpen ? popupReturn : focusPlace
    if itemList.isOpen { itemList.close(.otherOpened) }
    popup.close(.otherOpened)
    confirmReturn = place
    endListFocusHold()
    confirmHost.isHidden = false
    confirmHost.didShow()
    needsLayout = true
    layoutSubtreeIfNeeded()
    window?.makeFirstResponder(confirmHost)
    NSAccessibility.post(
      element: self, notification: .layoutChanged, userInfo: [.uiElements: [confirmHost]])
    confirmFocusWatch = watchFocus(
      in: confirmHost, onLeave: { [weak self] in self?.confirm.close(.focusLeft) },
      onFall: { [weak self] in self?.confirm.close(.itemGone) })
  }

  private func confirmDidClose(_ dismissal: EditorDismissal) {
    confirmFocusWatch = nil
    containerDidClose(dismissal)
    if dismissal.returnsFocus { returnFocus(to: confirmReturn) }
    confirmHost.didClose()
    confirmHost.isHidden = true
    NSAccessibility.post(element: self, notification: .layoutChanged)
  }

  override func accessibilityChildren() -> [Any]? {
    confirm.isShown ? [confirmHost] : super.accessibilityChildren()
  }
}
