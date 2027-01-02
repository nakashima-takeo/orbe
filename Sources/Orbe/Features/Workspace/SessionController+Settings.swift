import Foundation
import OrbeSound

extension SessionController {
  func applySetting(
    _ change: SettingChange, scope: SettingsScope, target: Workspace? = nil
  ) {
    let target = target ?? current
    let previousGlobal = settingsStore.global
    let previousOverride = target.settingsOverride
    switch scope {
    case .global:
      settingsStore.applyGlobal(change)
    case .workspace:
      guard SettingsRegistry.descriptor(change.id).allowsWorkspaceOverride else { return }
      var override = target.settingsOverride ?? SettingsLayer()
      override.apply(change)
      target.settingsOverride = override.isEmpty ? nil : override
      scheduleSave()
    }
    if SettingsRegistry.customSoundSourceIDs.contains(change.id) { collectCustomSoundGarbage() }
    notify(.settingApplied(change, scope, target))
    reflectInHarness(
      change, scope: scope, target: target,
      previousGlobal: previousGlobal, previousOverride: previousOverride)
  }

  func setDefaultAgent(_ command: String) {
    let scope: SettingsScope =
      current.settingsOverride?[SettingKeys.defaultAgent] != nil ? .workspace : .global
    applySetting(SettingChange(SettingKeys.defaultAgent, command), scope: scope)
  }

  func setLanguage(_ language: Language) {
    localization.language = language
    AppStatePersistence.update { $0.preferredLanguage = language.rawValue }
    notify(.chromeChanged)
  }

  func collectCustomSoundGarbage() {
    var referenced: Set<String> = []
    var layers = [settingsStore.global]
    layers += workspaces.compactMap(\.settingsOverride)
    for layer in layers {
      referenced.formUnion(SettingKeys.customSoundSources.compactMap { layer[$0]?.file })
    }
    CustomSoundStore.collectGarbage(referenced: referenced)
  }
}
