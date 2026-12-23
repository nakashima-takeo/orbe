import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// Stash のツールバー・ポップオーバー・確認待ち中の予約の行の静止画（Dark / Light ペア）。
extension DesignGallerySnapshotTests {
  func renderHarnessStashSnapshots(size: NSSize, dir: URL) throws {
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessStashComposingModel()),
      size: size, name: "harness_stash_toolbar.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessStashComposingModel(hasRunningTurn: true)),
      size: NSSize(width: 560, height: 520), name: "harness_stash_toolbar_narrow.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessStashQueuedDuringInquiryModel()),
      size: size, name: "harness_stash_inquiry_queued.png", dir: dir)

    let sample = DesignSceneFixtures.harnessSampleStashItems
    let stage = { (items: [HarnessStashItem], hasRunningTurn: Bool) in
      DesignSceneFixtures.harnessUsageStreamModel(
        hasRunningTurn: hasRunningTurn, stashItems: items)
    }
    try writeStashPopover(stage(sample, false), size: size, name: "harness_popover_stash", dir: dir)
    try writeStashPopover(
      stage(sample, true), size: size, name: "harness_popover_stash_editing", dir: dir
    ) { $0.beginEditing(.item(seq: 2)) }
    try writeStashPopover(
      stage(sample, false), size: size, name: "harness_popover_stash_adding", dir: dir
    ) { $0.beginEditing(.add) }
    try writeStashPopover(
      stage([], false), size: size, name: "harness_popover_stash_empty", dir: dir)
    try writeStashPopover(
      stage(DesignSceneFixtures.harnessCrowdedStashItems, false), size: size,
      name: "harness_popover_stash_crowded", dir: dir)
    try writeStashPopover(
      DesignSceneFixtures.harnessStashQueuedDuringInquiryModel(),
      size: NSSize(width: 760, height: 400), name: "harness_popover_stash_low_window", dir: dir)
    try writeStashPopover(
      DesignSceneFixtures.harnessDraftModel(stashItems: sample), size: size,
      name: "harness_popover_stash_below", dir: dir)
  }

  private func writeStashPopover(
    _ stream: HarnessStreamModel, size: NSSize, name: String, dir: URL,
    prepare: (HarnessStashPopoverModel) -> Void = { _ in }
  ) throws {
    let popover = HarnessStashPopoverModel(workspaceId: UUID(), tabId: 1, stream: stream)
    prepare(popover)
    let anchor = HarnessPopoverShotAnchor(stream: stream, kind: .stash)
    try writePNG(
      HarnessPopoverShotStage(stream: stream, anchor: anchor) {
        HarnessStashPopoverCard(model: popover, maxHeight: $0)
      },
      size: size, name: "\(name).png", dir: dir, until: { anchor.isShown })
  }
}
