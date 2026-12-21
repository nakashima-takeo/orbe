import AppKit
import XCTest

@testable import Orbe

/// 浮遊コンポーザーカードのライブ表示の移り変わり（待機 → 思考 → ツール実行 → 生成 → 子待ち →
/// 確認待ちの折りたたみ・予約入力展開 → 裏稼働 → 完了）を 1 枚の host と実焦点で撮る。
extension DesignFlowSnapshotTests {
  private typealias Fixtures = DesignSceneFixtures

  func testHarnessLiveActivityFlow() throws {
    let model = Fixtures.harnessLiveStageModel(
      sessions: [Fixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
      hasRunningTurn: false)
    let apply: (HarnessStreamModel) -> Void = { next in
      model.previewSource = next.previewSource
      model.reloadAll()
    }
    try runInteractiveHarnessFlow(
      name: "harness_live_activity_flow",
      model: model,
      focus: .composer,
      size: NSSize(width: 920, height: 680),
      steps: harnessLiveRunSteps(model: model, apply: apply)
        + harnessLiveSettleSteps(model: model, apply: apply)
    )
  }

  /// 待機からターン実行中の各フェーズ（思考・ツール実行・生成・子待ち）までの段。
  private func harnessLiveRunSteps(
    model: HarnessStreamModel, apply: @escaping (HarnessStreamModel) -> Void
  ) -> [InteractiveFlowStep] {
    let working = [Fixtures.harnessLiveSession("s1", seq: 1, state: .working)]
    return [
      InteractiveFlowStep(label: "idle", action: {}),
      InteractiveFlowStep(
        label: "thinking",
        action: {
          apply(
            Fixtures.harnessLiveStageModel(
              sessions: working,
              pendingBySession: [
                "s1": [.thought(text: "確認待ちの到着時に入力欄の焦点をどこへ逃がすかを検討する。")]
              ],
              hasRunningTurn: true))
        }),
      InteractiveFlowStep(
        label: "running_tool",
        action: {
          apply(Fixtures.harnessLiveRunningModel())
          _ = model.composer.handleInterruptEscape()
        }),
      InteractiveFlowStep(
        label: "scrolled_away",
        action: {
          model.composer.disarmInterrupt()
          model.updateNearBottom(false, in: "s1")
        },
        ready: { model.showsComposerLiveStatus }),
      InteractiveFlowStep(
        label: "returned_to_bottom",
        action: {
          model.updateNearBottom(true, in: "s1")
        },
        ready: { !model.showsComposerLiveStatus }),
      InteractiveFlowStep(
        label: "streaming",
        action: {
          apply(
            Fixtures.harnessLiveStageModel(
              sessions: working,
              pendingBySession: ["s1": Fixtures.harnessLiveStreamingPending()],
              hasRunningTurn: true))
        }),
      InteractiveFlowStep(
        label: "waiting_children",
        action: { apply(Fixtures.harnessLiveWaitingChildrenModel()) }),
    ]
  }

  private func harnessLivePermissionStageModel(includeInquiry: Bool) -> HarnessStreamModel {
    Fixtures.harnessLiveStageModel(
      sessions: Fixtures.harnessLiveParallelSessions(
        parentState: includeInquiry ? .permission : .working),
      pendingBySession: Fixtures.harnessLiveParallelChildPending(),
      inquiries: includeInquiry
        ? [
          HarnessInquiry(
            id: "p-live", sessionId: "s1",
            kind: Fixtures.harnessSamplePermissionInquiry().kind)
        ]
        : [],
      hasRunningTurn: true)
  }

  /// 確認待ちの折りたたみと予約入力の展開、裏稼働、完了までの段。
  private func harnessLiveSettleSteps(
    model: HarnessStreamModel, apply: @escaping (HarnessStreamModel) -> Void
  ) -> [InteractiveFlowStep] {
    [
      InteractiveFlowStep(
        label: "permission_collapsed",
        action: { apply(self.harnessLivePermissionStageModel(includeInquiry: true)) },
        ready: { !model.showsComposerInput }),
      InteractiveFlowStep(
        label: "permission_expanded",
        action: {
          apply(self.harnessLivePermissionStageModel(includeInquiry: false))
          model.composer.updateDraftFromUser("許可後に差分のテストも追加してください")
          apply(self.harnessLivePermissionStageModel(includeInquiry: true))
        },
        ready: { model.showsComposerInput }),
      InteractiveFlowStep(
        label: "permission_recollapsed",
        action: {
          model.composer.updateDraftFromUser("")
          model.focusInquiryDock()
        },
        ready: { !model.showsComposerInput }),
      InteractiveFlowStep(
        label: "background_working",
        action: {
          model.composer.updateDraftFromUser("")
          apply(
            Fixtures.harnessLiveStageModel(
              sessions: Fixtures.harnessLiveParallelSessions(parentState: .idle),
              pendingBySession: Fixtures.harnessLiveParallelChildPending(),
              hasRunningTurn: false))
        }),
      InteractiveFlowStep(
        label: "completed",
        action: {
          apply(
            Fixtures.harnessLiveStageModel(
              sessions: [Fixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
              entriesBySession: ["s1": Fixtures.harnessLiveCompletedEntries()],
              hasRunningTurn: false))
        }),
    ]
  }

  /// 親ハンドオフ境界線の折りたたみ → クリック展開 → `⌃O` 全折りたたみ。
  func testHarnessHandoffDividerFlow() throws {
    let model = DesignSceneFixtures.harnessHandoffStreamModel()
    let handoffId = try XCTUnwrap(
      model.displayedItems.first { item in
        if case .parentHandoff = item.kind { return true }
        return false
      }?.id)
    try flow(
      "harness_handoff_divider_flow", size: NSSize(width: 920, height: 680),
      render: { harnessFlowStage(model) }, appearances: [true, false],
      steps: [
        ("collapsed", {}),
        ("expanded", { model.toggleLogExpanded(handoffId) }),
        ("expand_all", { model.toggleExpandAllLogs() }),
        ("collapse_all", { model.toggleExpandAllLogs() }),
      ])
  }
}
