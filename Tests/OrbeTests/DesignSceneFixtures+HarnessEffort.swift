import Foundation

@testable import Orbe

@MainActor
extension DesignSceneFixtures {
  static func harnessEffortStreamModel() -> HarnessStreamModel {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .codex, parentId: nil, agent: nil, agentSource: nil,
        model: "gpt-5.6-luna", effort: "medium", state: .idle),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .claude, parentId: "s1", agent: "test-writer", agentSource: .user,
        model: "sonnet", effort: "medium", state: .done),
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/github/orbe", sessions: sessions,
      entriesBySession: ["s1": harnessEffortRootEntries(), "s2": harnessEffortChildEntries()],
      expandAllLogs: true, previewNow: designOpenedAt, usageStore: harnessPreviewUsageStore(),
      workingLocation: harnessWorkingLocation())
    model.configurePreviewInteraction(isLive: true, hasRunningTurn: false, approvalPolicy: .auto)
    return model
  }

  private static func harnessEffortRootEntries() -> [HarnessEntry] {
    [
      harnessHumanInput("設計の穴を洗い出してください"),
      .message(text: "保存と復元の順序に 2 件の競合があります。"),
      harnessCompleted(.codex, "gpt-6.3-astra", effort: "ultra", durationMs: 188_000),
      .model(
        HarnessModelEntry(
          result: .switched, requested: "gpt-5.6-luna", current: "gpt-5.6-luna", options: [],
          error: nil)),
      harnessHumanInput("テストの追加は子に任せてください"),
      .agentStarted(
        HarnessAgentStartedEntry(
          child: "s2", childKind: .claude, agent: "test-writer", agentSource: .user, skill: nil,
          group: nil, model: "sonnet", assigned: true)),
      .message(text: "テスト 4 件を追加しました。"),
      harnessCompleted(.codex, "gpt-5.6-luna", effort: "medium", durationMs: 102_000),
    ]
  }

  private static func harnessEffortChildEntries() -> [HarnessEntry] {
    [
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .fromParent, summary: "競合を再現するテストの追加",
          shown: "保存と復元の競合を再現するテストを追加してください")
      ]),
      .message(text: "保存と復元が重なる順序を固定し、競合を再現するテストを追加しました。"),
      harnessCompleted(.claude, "sonnet", effort: "medium", durationMs: 48_300),
    ]
  }

  private static func harnessHumanInput(_ text: String) -> HarnessEntry {
    .delivered(items: [HarnessDeliveredItem(kind: .human, summary: text, shown: text)])
  }

  private static func harnessCompleted(
    _ kind: HarnessAgentKind, _ model: String, effort: String?, durationMs: Int
  ) -> HarnessEntry {
    .outcome(
      .completed(
        waits: [], reportedTo: nil, held: false,
        meta: HarnessTurnMeta(kind: kind, model: model, effort: effort, durationMs: durationMs)))
  }
}
