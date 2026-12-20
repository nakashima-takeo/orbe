import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// 作業まとめ行の 2 段展開（委譲ロール併記・ステップ行モデル名と `開く ›`）・`⌃O` 一括開閉・
/// 完了済み作業グループ展開維持とストリーム末尾進行中 1 行の独立更新の振る舞いスナップショット。
extension DesignFlowSnapshotTests {
  /// 既定の折りたたみ → 2 ターン目（委譲含む）のまとめ行展開 → 1 ターン目のステップ第 2 段（diff）→
  /// `⌃O` 全展開 → `⌃O` 全折りたたみ → 最終ターンの完了済みまとめ行を開いたまま進行中ステップが確定し
  /// 次のツールが末尾 1 行で動き続ける（二重表示なし・展開維持）。
  func testHarnessWorkGroupFlow() throws {
    let model = DesignSceneFixtures.harnessWorkGroupModel()
    let groups = model.displayedItems.workGroups
    let firstGroup = try XCTUnwrap(groups.first)
    let delegatedGroup = try XCTUnwrap(groups.first { !$0.delegatedRoles.isEmpty })
    let editStepId = try XCTUnwrap(firstGroup.steps.first { $0.category == .edit }?.id)
    let latestGroupId = try XCTUnwrap(groups.last?.id)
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
        ("group_open", { model.toggleLogExpanded(delegatedGroup.id) }),
        (
          "step_diff_open",
          {
            model.toggleLogExpanded(firstGroup.id)
            model.toggleLogExpanded(editStepId)
          }
        ),
        ("expand_all", { model.toggleExpandAllLogs() }),
        ("collapse_all", { model.toggleExpandAllLogs() }),
        (
          "running_advanced",
          {
            model.toggleLogExpanded(latestGroupId)
            DesignSceneFixtures.advanceHarnessWorkGroupRunningTurn(model)
          }
        ),
      ])
  }
}
