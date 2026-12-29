import AppKit
import OrbeSound

extension WindowController {
  func playNotificationSound(_ notification: ChromeNotification) {
    guard let event = notification.soundEvent,
      let plan = AgentSoundDecision.plan(event: event, settings: notification.settings)
    else { return }
    soundPlayer.play(plan.source, event: plan.event, volume: plan.volume)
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
