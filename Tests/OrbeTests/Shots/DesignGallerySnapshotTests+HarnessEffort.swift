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
