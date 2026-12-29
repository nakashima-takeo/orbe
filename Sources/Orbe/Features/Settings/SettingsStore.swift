import Foundation

final class SettingsStore {
  private(set) var global: SettingsLayer

  init(global: SettingsLayer = SettingsPersistence.loadGlobal()) {
    self.global = global
  }

  func applyGlobal(_ change: SettingChange) {
    global.apply(change)
    SettingsPersistence.saveGlobal(global)
  }

  func effective(override: SettingsLayer?) -> EffectiveSettings {
    EffectiveSettings(override.map { global.overlaid(with: $0.strippingGlobalOnly()) } ?? global)
  }
}
