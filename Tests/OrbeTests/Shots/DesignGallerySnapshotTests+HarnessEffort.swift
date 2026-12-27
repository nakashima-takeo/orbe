import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderHarnessDefaultEffortSnapshots(size: NSSize, dir: URL) throws {
    let blocked = try HarnessEffortScene()
    blocked.state = HarnessModelTargetState(
      currentKind: .claude, currentModel: "opus", modelSwitchBlocker: .turnActive,
      parentHandoffBlocker: nil)
    try writeModelPopover(
      blocked, blocked.makePalette(), name: "harness_popover_model_effort_blocked",
      size: size, dir: dir)

    let longModel = "claude-opus-4-7-20260514-extended-thinking-preview"
    let crowded = try HarnessEffortScene(claudeModels: ["opus", longModel, "sonnet"])
    try crowded.configStore.setDefaultEffort("medium", kind: .claude, model: longModel)
    crowded.usageStore.handleSignal(
      .claudeRateLimitReceived(
        HarnessACPClaudeRateLimit(
          rateLimitType: "seven_day_opus", status: .exceeded, utilization: 1,
          resetsAt: DesignSceneFixtures.designOpenedAt.addingTimeInterval(86_400))))
    try writeModelPopover(
      crowded, crowded.makePalette(), name: "harness_popover_model_effort_crowded",
      size: size, dir: dir)

    let cliDefault = try HarnessEffortScene()
    let cliDefaultPalette = openEfforts(in: cliDefault, of: "claude/option/sonnet")
    pumpMain(until: { cliDefaultPalette.effortEditor?.content.rows.first?.note != nil })
    try writeModelPopover(
      cliDefault, cliDefaultPalette, name: "harness_popover_default_effort_cli_default",
      size: size, dir: dir)

    let fetching = try HarnessEffortScene()
    let gate = AsyncGate()
    fetching.provider.gates.set([gate])
    let fetchingPalette = openEfforts(in: fetching, of: "codex/option/gpt-5.6-luna")
    try writeModelPopover(
      fetching, fetchingPalette, name: "harness_popover_default_effort_fetching",
      size: size, dir: dir)
    gate.release()

    let failed = try HarnessEffortScene()
    failed.provider.outcomes.set([.codex: .failed("codex-acp の応答がタイムアウトしました。")])
    let failedPalette = openEfforts(in: failed, of: "codex/option/gpt-5.6-luna")
    pumpMain(until: {
      if case .failure = failedPalette.effortEditor?.content.notice { true } else { false }
    })
    try writeModelPopover(
      failed, failedPalette, name: "harness_popover_default_effort_failed", size: size, dir: dir)

    let refused = try HarnessEffortScene(isConfigAvailable: false)
    let refusedPalette = openEfforts(in: refused, of: "claude/option/opus")
    refusedPalette.move(1)
    refusedPalette.activate()
    try writeModelPopover(
      refused, refusedPalette, name: "harness_popover_default_effort_save_failed",
      size: size, dir: dir)
  }

  func renderHarnessConversationEffortSnapshots(size: NSSize, dir: URL) throws {
    let narrow = try HarnessEffortScene()
    narrow.report(kind: .agy, model: "gemini-4-neon-experimental", effort: "medium")
    try writePNG(
      harnessStage(narrow.stream), size: NSSize(width: 420, height: 420),
      name: "harness_toolbar_effort_narrow.png", dir: dir)

    let switching = try HarnessEffortScene()
    switching.report(
      model: "opus", effort: "default", hasRunningTurn: true, isModelSwitching: true)
    try writePNG(
      harnessStage(switching.stream), size: size,
      name: "harness_toolbar_effort_switching.png", dir: dir)

    let rejected = try HarnessEffortScene()
    let rejectedPalette = rejected.makeConversationPalette(
      applyEffort: .sync { _ in .rejected("effort「low」は現在の選択肢に存在しません。") })
    rejectedPalette.tap("low")
    try writeEffortPopover(
      rejected, rejectedPalette, name: "harness_popover_effort_rejected", size: size, dir: dir)

    let submitting = try HarnessEffortScene()
    let gate = AsyncGate()
    let submittingPalette = submitting.makeConversationPalette(
      applyEffort: .async { _ in
        _ = await gate.wait()
        return .changed
      })
    submittingPalette.tap("low")
    try writeEffortPopover(
      submitting, submittingPalette, name: "harness_popover_effort_submitting",
      size: size, dir: dir)
    gate.release()
  }

  private func writeEffortPopover(
    _ scene: HarnessEffortScene, _ palette: HarnessEffortPaletteModel, name: String,
    size: NSSize, dir: URL
  ) throws {
    let anchor = HarnessPopoverShotAnchor(stream: scene.stream, kind: .effort)
    try writePNG(
      HarnessPopoverShotStage(
        stream: scene.stream, anchor: anchor, preferredWidth: palette.preferredWidth
      ) {
        HarnessEffortPopoverCard(model: palette, maxHeight: $0)
      },
      size: size, name: "\(name).png", dir: dir, until: { anchor.isShown })
  }

  private func openEfforts(in scene: HarnessEffortScene, of rowId: String)
    -> HarnessModelPaletteModel
  {
    let palette = scene.makePalette()
    palette.tapEfforts(of: rowId)
    return palette
  }

  private func writeModelPopover(
    _ scene: HarnessEffortScene, _ palette: HarnessModelPaletteModel, name: String,
    size: NSSize, dir: URL
  ) throws {
    let anchor = HarnessPopoverShotAnchor(stream: scene.stream, kind: .model)
    try writePNG(
      HarnessPopoverShotStage(stream: scene.stream, anchor: anchor) {
        HarnessModelPopoverCard(model: palette, maxHeight: $0)
      },
      size: size, name: "\(name).png", dir: dir, until: { anchor.isShown })
  }
}
