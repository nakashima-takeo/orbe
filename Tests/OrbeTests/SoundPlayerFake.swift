import Foundation
import OrbeSound

@testable import Orbe

final class SoundPlayerFake: AgentSoundPlaying {
  struct Played: Equatable {
    let source: ResolvedSource
    let event: AgentSoundEvent
    let volume: Int

    static func synth(_ family: NotificationSound, event: AgentSoundEvent, volume: Int) -> Played {
      Played(source: .synth(family), event: event, volume: volume)
    }
  }

  private(set) var played: [Played] = []
  private(set) var stopCount = 0

  func play(_ source: ResolvedSource, event: AgentSoundEvent, volume: Int) {
    played.append(Played(source: source, event: event, volume: volume))
  }

  func stopPreview() { stopCount += 1 }
}
