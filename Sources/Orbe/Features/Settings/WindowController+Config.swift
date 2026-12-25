import AppKit

extension WindowController {
  func activeEffectiveSettings() -> EffectiveSettings {
    guard workspaces.indices.contains(activeWorkspace) else {
      return settingsStore.effective(override: nil)
    }
    return settingsStore.effective(override: current.settingsOverride)
  }

  func applyActiveWorkspaceConfig() {
    let settings = activeEffectiveSettings()
    agentIconResolver.symbols = AgentStateIcon.decode(settings[SettingKeys.agentStateIcons])
    fontResolver.emojiFont =
      settings[SettingKeys.emojiFont] == .noto ? TitleGlyphs.notoEmoji : nil
    fontResolver.tabTitleFont =
      settings[SettingKeys.tabTitleFontFamily]
      .flatMap { FontCatalog.resolve(family: $0, size: Theme.Typography.chrome.pointSize) }
      ?? Theme.Typography.chrome
    NSApp.appearance = settings[SettingKeys.theme].appearance
    GuiConfig.regenerate(from: settings)
    scheduleConfigReload()
    for workspace in workspaces {
      for tab in workspace.tabs { tab.group.view.editor.settingsDidChange() }
    }
  }
}
