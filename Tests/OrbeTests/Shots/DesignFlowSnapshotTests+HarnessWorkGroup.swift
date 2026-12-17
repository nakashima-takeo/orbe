import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// 作業まとめ行の 2 段展開・`⌃O` 一括開閉・確定＋進行中の実行中統合と展開維持の振る舞いスナップショット。
extension DesignFlowSnapshotTests {
  /// 既定の折りたたみ → まとめ行で第 1 段 → ステップ行で第 2 段（diff）→ `⌃O` 全展開 → `⌃O` 全折りたたみ →
  /// 実行中まとめ行を開いたまま進行中ステップが確定し次のステップが始まる（展開を維持）。
  func testHarnessWorkGroupFlow() throws {
    let model = DesignSceneFixtures.harnessWorkGroupModel()
    let groups = model.displayedItems.workGroups
    let firstGroup = try XCTUnwrap(groups.first)
    let editStepId = try XCTUnwrap(firstGroup.steps.first { $0.category == .edit }?.id)
    let runningGroupId = try XCTUnwrap(groups.last { $0.isRunning }?.id)
    try flow(
      "harness_work_group_flow", size: NSSize(width: 920, height: 900),
      render: {
        HarnessTabScreenView(model: model)
          .environment(\.chromeTranslucency, ChromeTranslucency())
          .environment(\.localization, LocalizationStore(language: .ja))
          .environment(\.chromeFontResolver, ChromeFontResolver())
      },
      appearances: [true, false],
      steps: [
        ("folded", {}),
        ("group_open", { model.toggleLogExpanded(firstGroup.id) }),
        ("step_diff_open", { model.toggleLogExpanded(editStepId) }),
        ("expand_all", { model.toggleExpandAllLogs() }),
        ("collapse_all", { model.toggleExpandAllLogs() }),
        (
          "running_merged",
          {
            model.toggleLogExpanded(runningGroupId)
            DesignSceneFixtures.advanceHarnessWorkGroupRunningTurn(model)
          }
        ),
      ])
  }
}
