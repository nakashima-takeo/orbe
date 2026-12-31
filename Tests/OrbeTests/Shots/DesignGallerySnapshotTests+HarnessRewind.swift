import AppKit

@testable import Orbe

extension DesignGallerySnapshotTests {
  private struct Shot {
    let name: String
    let stage: DesignSceneFixtures.HarnessRewindStage
    var turnsWithoutPosition = 0
  }

  func renderHarnessRewindSnapshots(size: NSSize, dir: URL) throws {
    let shots = [
      Shot(name: "armed", stage: .idle),
      Shot(name: "selecting", stage: .selecting(position: 5)),
      Shot(name: "selecting_earlier", stage: .selecting(position: 3)),
      Shot(name: "unavailable", stage: .selecting(position: 1), turnsWithoutPosition: 2),
      Shot(name: "failed", stage: .selecting(position: 4, hasFailed: true)),
      Shot(name: "submitting", stage: .submitting(position: 4)),
    ]
    for shot in shots {
      try writeInteractiveHarnessPair(
        InteractiveHarnessShot(
          name: "harness_rewind_\(shot.name).png",
          size: size,
          focus: .composer,
          makeModel: {
            DesignSceneFixtures.harnessRewindModel(
              shot.stage, turnsWithoutPosition: shot.turnsWithoutPosition)
          },
          prepare: {
            $0.scrollToBottom(in: $0.rootSessionId)
            if case .idle = shot.stage { _ = $0.composer.handleEscape(for: .rewind) }
          }
        ),
        dir: dir)
    }
  }
}
