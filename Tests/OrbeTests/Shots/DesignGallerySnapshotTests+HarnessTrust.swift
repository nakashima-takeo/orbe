import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderHarnessTrustSnapshots(size: NSSize, dir: URL) throws {
    let narrow = NSSize(width: 420, height: 560)
    let folder = DesignSceneFixtures.harnessTrustTarget(
      "~/Downloads/sample-project", kind: .directory)
    let long = DesignSceneFixtures.harnessTrustTarget(DesignSceneFixtures.harnessTrustLongFolder)
    let shots = [
      harnessTrustShot("fresh", size: size) { DesignSceneFixtures.harnessTrustFreshModel() },
      harnessTrustShot("folder", size: size) {
        DesignSceneFixtures.harnessTrustFreshModel(target: folder)
      },
      harnessTrustShot("resume", size: size) { DesignSceneFixtures.harnessTrustResumeModel() },
      harnessTrustShot("long_path", size: size) {
        DesignSceneFixtures.harnessTrustFreshModel(target: long)
      },
      harnessTrustShot("narrow", size: narrow) {
        DesignSceneFixtures.harnessTrustFreshModel(target: long)
      },
    ]
    for shot in shots { try writeInteractiveHarnessPair(shot, dir: dir) }
  }

  private func harnessTrustShot(
    _ name: String, size: NSSize, makeModel: @escaping () -> HarnessStreamModel
  ) -> InteractiveHarnessShot {
    InteractiveHarnessShot(
      name: "harness_trust_\(name).png", size: size, focus: .dock, makeModel: makeModel)
  }
}
