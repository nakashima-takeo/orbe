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
    guard updateState.ready != nil else { return }
    updateState.dismissToast()
    model.overlay = .updateChanges
    updateState.focusChanges()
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
    guard !model.overlay.isModal else { return }
    showSettingsPalette()
    model.settingsPalette?.drillIntoUpdate()
    updateState.onCheckNow()
  }
}
