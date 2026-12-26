import AppKit
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderHarnessSlashSnapshots(size: NSSize, dir: URL) throws {
    let open: (HarnessStreamModel) -> Void = { $0.composer.updateDraftFromUser("/") }
    let loaded: (HarnessStreamModel) -> Bool = { $0.composer.slashCandidates.count > 60 }
    for (name, language) in [
      ("harness_composer_slash", Language.ja), ("harness_composer_slash_en", .en),
    ] {
      try writeInteractiveHarnessPair(
        InteractiveHarnessShot(
          name: "\(name).png", size: size, focus: .composer,
          makeModel: { DesignSceneFixtures.harnessComposerSlashModel() },
          prepare: open, waitUntil: loaded, language: language),
        dir: dir)
    }
    for (name, width) in [("wide", CGFloat(920)), ("narrow", 480)] {
      try writeInteractiveHarnessPair(
        InteractiveHarnessShot(
          name: "harness_composer_slash_long_name_\(name).png",
          size: NSSize(width: width, height: size.height), focus: .composer,
          makeModel: { DesignSceneFixtures.harnessComposerSlashModel() },
          prepare: { $0.composer.updateDraftFromUser("/re") },
          waitUntil: { $0.composer.slashCandidates.count == 4 }),
        dir: dir)
    }
  }

  func renderHarnessDraftSlashSnapshots(size: NSSize, dir: URL) throws {
    for (name, commands) in [
      ("harness_draft_slash_below", DesignSceneFixtures.harnessSampleCLICommands()),
      ("harness_draft_slash_below_without_list", []),
    ] {
      try writeInteractiveHarnessPair(
        InteractiveHarnessShot(
          name: "\(name).png", size: size, focus: .composer,
          makeModel: {
            DesignSceneFixtures.harnessDraftModel(
              actions: DesignSceneFixtures.harnessSlashActions { commands })
          },
          prepare: { $0.composer.updateDraftFromUser("/") },
          waitUntil: { $0.composer.slashCandidates.count > (commands.isEmpty ? 4 : 60) }),
        dir: dir)
    }
  }
}
