import AppKit
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHarnessComposerFlow() throws {
    var commands = Array(DesignSceneFixtures.harnessSampleCLICommands().prefix(3))
    let model = DesignSceneFixtures.makeLiveStreamModel(
      inquiries: [],
      hasRunningTurn: true,
      actions: DesignSceneFixtures.harnessSlashActions { commands }
    )
    try runInteractiveHarnessFlow(
      name: "harness_composer_flow",
      model: model,
      focus: .composer,
      size: NSSize(width: 920, height: 680),
      steps: [
        InteractiveFlowStep(
          label: "idle_draft",
          action: { model.composer.updateDraftFromUser("テスト結果を確認してください") }),
        InteractiveFlowStep(
          label: "slash_open",
          action: { model.composer.updateDraftFromUser("/") },
          ready: { model.composer.slashCandidates.count == 6 }),
        InteractiveFlowStep(
          label: "slash_selected", action: { model.composer.moveSlashSelection(delta: -1) }),
        InteractiveFlowStep(
          label: "slash_list_arrived",
          action: {
            commands = DesignSceneFixtures.harnessSampleCLICommands()
            model.syncRuntimeSnapshot()
          },
          ready: { model.composer.slashCandidates.count > 60 }),
        InteractiveFlowStep(
          label: "slash_moved_down",
          action: { for _ in 0..<8 { model.composer.moveSlashSelection(delta: 1) } }),
        InteractiveFlowStep(
          label: "slash_last",
          action: {
            model.composer.updateDraftFromUser("/t")
            model.composer.updateDraftFromUser("/")
            model.composer.moveSlashSelection(delta: -1)
          }),
        InteractiveFlowStep(
          label: "slash_hidden_partial_name",
          action: { model.composer.updateDraftFromUser("/confi") }),
        InteractiveFlowStep(
          label: "slash_hidden_full_name",
          action: { model.composer.updateDraftFromUser("/config") }),
        InteractiveFlowStep(
          label: "slash_filtered",
          action: { model.composer.updateDraftFromUser("/sec") }),
        InteractiveFlowStep(
          label: "slash_expanded",
          action: { model.composer.completeSlashSelection(via: .tab) }),
        InteractiveFlowStep(
          label: "interrupt_armed",
          action: {
            model.composer.updateDraftFromUser("")
            _ = model.composer.handleEscape(for: .interrupt)
          }),
      ]
    )
  }
}
