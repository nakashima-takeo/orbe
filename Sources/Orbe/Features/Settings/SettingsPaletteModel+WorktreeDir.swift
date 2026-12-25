import Foundation

extension SettingsPaletteModel {
  func activateWorktreeDirPresetRow() {
    let presets = WorktreePathTemplate.presets
    if render.selected == worktreeDirCustomRow {
      drillIntoWorktreeDirCustom()
      return
    }
    guard presets.indices.contains(render.selected) else { return }
    assign(SettingChange(SettingKeys.worktreeDir, presets[render.selected].template))
    returnToRoot()
  }

  func confirmWorktreeDir() {
    let text = render.query.trimmingCharacters(in: .whitespaces)
    if text.isEmpty {
      assign(SettingChange(SettingKeys.worktreeDir, nil))
      returnToRoot()
      return
    }
    if let error = WorktreePathTemplate.validate(text) {
      worktreeDirError = worktreeDirErrorText(error)
      rebuild()
      return
    }
    assign(SettingChange(SettingKeys.worktreeDir, text))
    returnToRoot()
  }

  private func worktreeDirErrorText(_ error: WorktreePathTemplate.ValidationError) -> String {
    switch error {
    case .unknownToken(let token):
      return localization.format(.settingsWorktreeDirErrUnknownToken, token)
    case .missingSlug: return localization.string(.settingsWorktreeDirErrMissingSlug)
    case .notAbsolute: return localization.string(.settingsWorktreeDirErrNotAbsolute)
    }
  }
}
