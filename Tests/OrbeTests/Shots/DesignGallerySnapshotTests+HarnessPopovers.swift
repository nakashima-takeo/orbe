import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネスのカード直結ポップオーバー 4 種・常時 Usage フッター帯・親ハンドオフ境界線の静止画（Dark / Light ペア）。
extension DesignGallerySnapshotTests {
  func renderHarnessPopoverSnapshots(dir: URL) throws {
    let size = NSSize(width: 920, height: 680)
    try renderHarnessUsageSnapshots(size: size, dir: dir)
    try renderHarnessModelPopoverSnapshots(size: size, dir: dir)
    try renderHarnessOtherPopoverSnapshots(size: size, dir: dir)
    try renderHarnessHandoffSnapshots(size: size, dir: dir)
  }

  private func renderHarnessUsageSnapshots(size: NSSize, dir: URL) throws {
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessUsageStreamModel()),
      size: size, name: "harness_usage_footer_normal.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessUsageStreamModel(tight: true)),
      size: NSSize(width: 560, height: 520), name: "harness_usage_footer_tight.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessUsageStreamModel(longBranch: true)),
      size: size, name: "harness_usage_footer_long_branch.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessUsageStreamModel(tight: true, longBranch: true)),
      size: NSSize(width: 560, height: 520), name: "harness_usage_footer_long_branch_narrow.png",
      dir: dir)
    try writePNG(
      HarnessUsageFooterShotGround(target: DesignSceneFixtures.harnessDraftUsageTarget())
        .environment(\.chromeTranslucency, ChromeTranslucency()),
      size: NSSize(width: 800, height: 64), name: "harness_usage_footer_draft.png", dir: dir)

    let stream = DesignSceneFixtures.harnessUsageStreamModel()
    let popover = DesignSceneFixtures.harnessUsagePopoverModel(stream: stream)
    let anchor = HarnessPopoverShotAnchor(stream: stream, kind: .usage)
    try writePNG(
      HarnessPopoverShotStage(stream: stream, anchor: anchor) {
        HarnessUsagePopoverCard(model: popover, maxHeight: $0)
      },
      size: size, name: "harness_popover_usage.png", dir: dir, until: { anchor.isShown })
  }

  private func renderHarnessModelPopoverSnapshots(size: NSSize, dir: URL) throws {
    let store = DesignSceneFixtures.harnessPreviewUsageStore()
    let stream = DesignSceneFixtures.harnessUsageStreamModel(usageStore: store)
    let palette = DesignSceneFixtures.harnessModelPopoverModel(usageStore: store)
    let anchor = HarnessPopoverShotAnchor(stream: stream, kind: .model)
    try writePNG(
      HarnessPopoverShotStage(stream: stream, anchor: anchor) {
        HarnessModelPopoverCard(model: palette, maxHeight: $0)
      },
      size: size, name: "harness_palette_model.png", dir: dir, until: { anchor.isShown })

    let blockedStream = DesignSceneFixtures.harnessUsageStreamModel(
      usageStore: store, hasRunningTurn: false)
    let blocked = DesignSceneFixtures.harnessModelPopoverModel(
      state: DesignSceneFixtures.harnessModelTargetState(
        parentHandoffBlocker: .activeChildrenOrWaits),
      usageStore: store)
    let blockedAnchor = HarnessPopoverShotAnchor(stream: blockedStream, kind: .model)
    try writePNG(
      HarnessPopoverShotStage(stream: blockedStream, anchor: blockedAnchor) {
        HarnessModelPopoverCard(model: blocked, maxHeight: $0)
      },
      size: size, name: "harness_popover_model_blocked_cross.png", dir: dir,
      until: { blockedAnchor.isShown })

    let draftStream = DesignSceneFixtures.harnessUsageStreamModel(usageStore: store)
    draftStream.popoverAnchorHost.placement = .below
    let draft = DesignSceneFixtures.harnessDraftModelPopoverModel(usageStore: store)
    let draftAnchor = HarnessPopoverShotAnchor(stream: draftStream, kind: .model)
    try writePNG(
      HarnessPopoverShotStage(
        anchor: draftAnchor,
        ground: { HarnessCenteredCardShotGround(stream: draftStream) },
        card: { HarnessModelPopoverCard(model: draft, maxHeight: $0) }),
      size: size, name: "harness_popover_model_below_anchor.png", dir: dir,
      until: { draftAnchor.isShown })
  }

  private func renderHarnessOtherPopoverSnapshots(size: NSSize, dir: URL) throws {
    for (policy, nextTurn, name) in [
      (HarnessApprovalPolicy.auto, false, "harness_palette_approval_policy.png"),
      (.never, false, "harness_palette_approval_policy_allow_all.png"),
      (.ask, true, "harness_palette_approval_policy_next_turn.png"),
    ] {
      let stream =
        nextTurn
        ? DesignSceneFixtures.harnessApprovalPolicyNextTurnDowngradeModel()
        : DesignSceneFixtures.harnessUsageStreamModel(approvalPolicy: policy)
      let palette = DesignSceneFixtures.harnessApprovalPolicyPopoverModel(
        currentPolicy: policy, hasRunningNextTurnApprovalSession: nextTurn)
      let anchor = HarnessPopoverShotAnchor(stream: stream, kind: .approvalPolicy)
      try writePNG(
        HarnessPopoverShotStage(stream: stream, anchor: anchor) {
          HarnessApprovalPolicyPopoverCard(model: palette, maxHeight: $0)
        },
        size: size, name: name, dir: dir, until: { anchor.isShown })
    }

    let stream = DesignSceneFixtures.harnessRichStreamModel(
      inspectedSessionId: "s6", usageStore: DesignSceneFixtures.harnessPreviewUsageStore())
    let sessions = DesignSceneFixtures.harnessSessionsPopoverModel(activeSessionId: "s6")
    let anchor = HarnessPopoverShotAnchor(stream: stream, kind: .sessions)
    try writePNG(
      HarnessPopoverShotStage(stream: stream, anchor: anchor) {
        HarnessSessionsPopoverCard(model: sessions, maxHeight: $0)
      },
      size: size, name: "harness_palette_sessions.png", dir: dir,
      until: { anchor.isShown })
  }

  private func renderHarnessHandoffSnapshots(size: NSSize, dir: URL) throws {
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessHandoffStreamModel()),
      size: size, name: "harness_stream_handoff_divider.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessHandoffStreamModel(expanded: true)),
      size: size, name: "harness_stream_handoff_divider_expanded.png", dir: dir)
  }
}
