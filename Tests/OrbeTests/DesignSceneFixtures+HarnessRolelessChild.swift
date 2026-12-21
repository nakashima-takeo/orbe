import Foundation

@testable import Orbe

/// 役割なしの子 `s3`（明示指定の `gpt-5.4 (codex)`）と、その下でネスト深さ上限 10 の `s13` まで続く連鎖を持つ会話。
extension DesignSceneFixtures {
  static func harnessRolelessChildSessions(live: Bool) -> [HarnessStreamSessionSummary] {
    let childState: HarnessSessionState = live ? .working : .idle
    return [
      harnessLiveSession(
        "s1", seq: 1, kind: .codex, model: "gpt-5.4", state: live ? .waitingChild : .idle),
      harnessLiveSession(
        "s2", seq: 2, kind: .codex, parentId: "s1", role: "implementer", model: "gpt-5.4",
        state: childState),
      harnessLiveSession(
        "s3", seq: 3, kind: .codex, parentId: "s1", model: "gpt-5.4", state: childState),
      harnessLiveSession(
        "s4", seq: 4, kind: .agy, parentId: "s1", role: "reviewer", model: "claude-opus-5-5",
        state: .done),
      harnessLiveSession(
        "s5", seq: 5, parentId: "s3", role: "explorer", model: "claude-opus-4-7",
        state: .waitingChild),
      harnessLiveSession(
        "s6", seq: 6, parentId: "s5", role: "spec-check", model: "claude-opus-4-7",
        state: .waitingChild),
      harnessLiveSession(
        "s7", seq: 7, kind: .codex, parentId: "s6", role: "test-writer", model: "gpt-5.4",
        state: .waitingChild),
    ] + rolelessDeepChain(state: childState)
  }

  /// `s7`（深さ 4）の下で深さ 10 の `s13` まで続く役割なしの子の連鎖。
  private static func rolelessDeepChain(state: HarnessSessionState) -> [HarnessStreamSessionSummary]
  {
    (8...13).map { seq in
      harnessLiveSession(
        "s\(seq)", seq: seq, kind: .codex, parentId: "s\(seq - 1)", model: "gpt-5.4",
        state: seq == 13 ? state : .waitingChild)
    }
  }

  private static func rolelessAgentStarted(
    _ child: String, role: String?, kind: HarnessAgentKind, model: String,
    autoFallbackDisabled: Bool = false
  ) -> HarnessEntry {
    .agentStarted(
      .init(
        child: child, childKind: kind, role: role, roleSource: role == nil ? nil : .user,
        skill: nil, group: nil, model: model, assigned: true,
        autoFallbackDisabled: autoFallbackDisabled))
  }

  private static func rolelessHandoff() -> HarnessParentHandoffEntry {
    HarnessParentHandoffEntry(
      fromKind: .claude, fromModel: "claude-opus-4-7", toKind: .codex, toModel: "gpt-5.4",
      recentTurnCount: 2,
      changedFiles: [
        HarnessHandoffChangedFile(
          path: "Sources/Orbe/Features/Harness/HarnessFallbackResolver.swift", addedLines: 84,
          removedLines: 6)
      ],
      totalChangedFileCount: 1,
      resumableChildren: [
        HarnessHandoffResumableChild(id: "s2", role: "implementer", kind: .codex, model: "gpt-5.4"),
        HarnessHandoffResumableChild(id: "s3", role: nil, kind: .codex, model: "gpt-5.4"),
      ],
      totalResumableChildCount: 2
    )
    .withReason(
      trigger: .quotaExhausted,
      meta: HarnessHandoffReasonMeta(
        poolLabel: "5h", thresholdPercent: nil,
        resetAtMs: HarnessConversationPersistence.millis(
          designOpenedAt.addingTimeInterval(42 * 60)),
        recoveredFromWait: false, candidateRank: nil))
  }

  private static func rolelessChildEntries() -> [String: [HarnessEntry]] {
    let request = "フォールバック解決の実装と単体テストを並列で進めて"
    let deepRequest = "HarnessFallbackResolver の境界値テストを追加してください。"
    return [
      "s1": [
        .delivered(items: [HarnessDeliveredItem(kind: .human, summary: request, shown: request)]),
        rolelessAgentStarted("s2", role: "implementer", kind: .codex, model: "gpt-5.4"),
        rolelessAgentStarted(
          "s3", role: nil, kind: .codex, model: "gpt-5.4", autoFallbackDisabled: true),
        rolelessAgentStarted("s4", role: "reviewer", kind: .agy, model: "claude-opus-5-5"),
        .parentHandoff(rolelessHandoff()),
        .message(text: "gpt-5.4 (codex) へ引き継ぎました。implementer と s3 の完了を待って統合テストを回します。"),
      ],
      "s3": [
        .delivered(items: [
          HarnessDeliveredItem(kind: .fromParent, summary: "調査", shown: "既存の解決規則を調べてください。")
        ]),
        rolelessAgentStarted("s5", role: "explorer", kind: .claude, model: "claude-opus-4-7"),
      ],
      "s13": [
        .delivered(items: [
          HarnessDeliveredItem(kind: .fromParent, summary: deepRequest, shown: deepRequest)
        ]),
        .message(text: "境界値（枠 0%・100%・温存中）のテストを追加しています。"),
      ],
    ]
  }

  /// 親 `s1` の画面。`live` では `s2`・`s3` が読み込み中で、親は子の完了を待っている。
  static func harnessRolelessChildStreamModel(live: Bool) -> HarnessStreamModel {
    let pending: [String: [HarnessPendingEntry]] =
      live
      ? [
        "s2": [
          .tool(
            HarnessToolEntry(
              id: "t-s2", title: "HarnessFallbackResolver.swift", kind: "read",
              status: .inProgress, content: [], output: ""))
        ],
        "s3": [
          .tool(
            HarnessToolEntry(
              id: "t-s3", title: "HarnessFallbackEvaluator.swift", kind: "read",
              status: .inProgress, content: [], output: ""))
        ],
      ] : [:]
    return harnessLiveStageModel(
      sessions: harnessRolelessChildSessions(live: live),
      entriesBySession: rolelessChildEntries(),
      pendingBySession: pending,
      waitsBySession: live ? ["s1": [.child("s2"), .child("s3")]] : [:],
      hasRunningTurn: live)
  }

  static func harnessRolelessChildSessionsPopoverModel() -> HarnessSessionsPaletteModel {
    HarnessSessionsPaletteModel(
      workspaceId: UUID(), tabId: 1,
      snapshot: HarnessSessionsPaletteModel.Snapshot(
        sessions: harnessRolelessChildSessions(live: true), inquiries: [],
        activeSessionId: "s13"))
  }

  /// 役割なしの子 `s3` の起動ステップと引き継ぎの境界線だけを開く。
  static func expandRolelessChildDetails(_ model: HarnessStreamModel) {
    for item in model.displayedItems {
      switch item.kind {
      case .parentHandoff:
        model.toggleLogExpanded(item.id)
      case .workGroup(let group):
        guard let step = group.steps.first(where: { $0.log.main == .raw("s3") }) else { continue }
        model.toggleLogExpanded(group.id)
        if !group.usesSingleStepDirectBody {
          model.toggleLogExpanded(step.id)
        }
      default:
        break
      }
    }
  }
}
