import AppKit

extension WindowController {
  var updateState: UpdateState { updaterService.state }

  func wireUpdateUI() {
    model.update = updateState
    updateState.onShowChanges = { [weak self] in self?.showUpdateChanges() }
    updateState.onCloseChanges = { [weak self] in self?.dismissUpdateChanges() }
    updaterService.startIfPermitted()
  }

  func showUpdateChanges() {
    guard !model.overlayMustStayOpen, updateState.ready != nil else { return }
    updateState.dismissToast()
    model.overlay = .updateChanges
    window.makeFirstResponder(nil)
    reconfirmFocusNextTick()
  }

  func dismissUpdateChanges() {
    guard model.overlay == .updateChanges else { return }
    if model.settingsPalette != nil {
      model.overlay = .settingsPalette
      model.settingsPalette?.focus()
    } else {
      model.overlay = .none
      focusSelection()
    }
    reconfirmFocusNextTick()
  }

  func showUpdateCheck() {
    guard !model.overlayMustStayOpen else { return }
    showSettingsPalette()
    model.settingsPalette?.drillIntoUpdate()
    updateState.onCheckNow()
  }

  func handleUpdateChangesKeyDown(_ event: NSEvent) -> Bool {
    guard model.overlay == .updateChanges else { return false }
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      .subtracting(.capsLock)
    switch event.keyCode {
    case 53 where modifiers.isEmpty:
      if !event.isARepeat { dismissUpdateChanges() }
      return true
    case 36 where modifiers.isEmpty,
      76 where modifiers.subtracting(.numericPad).isEmpty:
      if !event.isARepeat { updateState.onRestartNow() }
      return true
    default:
      return false
    }
  }
}
