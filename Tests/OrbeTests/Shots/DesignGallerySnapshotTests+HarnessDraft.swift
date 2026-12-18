import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネスの 0 ターン目ドラフト・初回接続中・初回接続失敗の静止画（Dark / Light ペア）。
extension DesignGallerySnapshotTests {
  func renderHarnessDraftSnapshots(size: NSSize, dir: URL) throws {
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessDraftModel()),
      size: size, name: "harness_draft_idle.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessDraftUninstalledCLIModel(.codex)),
      size: size, name: "harness_draft_uninstalled_cli.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessDraftModel()),
      size: NSSize(width: 600, height: 500), name: "harness_draft_narrow.png", dir: dir)
    try writeInteractiveHarnessPair(
      InteractiveHarnessShot(
        name: "harness_draft_slash_below.png",
        size: size,
        focus: .composer,
        makeModel: {
          DesignSceneFixtures.harnessDraftModel(
            actions: HarnessStreamActions(loadTrustedSkills: { _ in
              DesignSceneFixtures.harnessSampleSlashSkills()
            }))
        },
        prepare: { $0.composer.updateDraftFromUser("/") },
        waitUntil: { $0.composer.slashCandidates.count >= 5 }
      ),
      dir: dir)

    let store = DesignSceneFixtures.harnessPreviewUsageStore()
    let stream = DesignSceneFixtures.harnessDraftModel(usageStore: store)
    let palette = DesignSceneFixtures.harnessDraftModelPopoverModel(
      stream: stream, usageStore: store)
    let anchor = HarnessPopoverShotAnchor(stream: stream, kind: .model)
    try writePNG(
      HarnessPopoverShotStage(stream: stream, anchor: anchor) {
        HarnessModelPopoverCard(model: palette, maxHeight: $0)
      },
      size: size, name: "harness_draft_popover_below.png", dir: dir, until: { anchor.isShown })

    try writePNG(
      harnessStage(DesignSceneFixtures.harnessFreshConnectingModel()),
      size: size, name: "harness_fresh_connecting.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessFreshConnectFailedModel()),
      size: size, name: "harness_fresh_connect_failed.png", dir: dir)
  }
}
