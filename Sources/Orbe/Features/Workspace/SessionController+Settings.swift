import Foundation
import OrbeSound

extension SessionController {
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
