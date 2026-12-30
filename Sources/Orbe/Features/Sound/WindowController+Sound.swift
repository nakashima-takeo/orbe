import AppKit
import OrbeSound

extension WindowController {
  func playNotificationSound(_ notification: ChromeNotification) {
    guard let event = notification.soundEvent,
      let plan = AgentSoundDecision.plan(event: event, settings: notification.settings)
    else { return }
    soundPlayer.play(plan.source, event: plan.event, volume: plan.volume)
  }
}
