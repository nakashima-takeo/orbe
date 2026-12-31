import Foundation

@testable import Orbe

extension DesignSceneFixtures {
  static func harnessLiveStageModel(
    sessions: [HarnessStreamSessionSummary],
    entriesBySession: [String: [HarnessEntry]]? = nil,
    pendingBySession: [String: [HarnessPendingEntry]] = [:],
    waitsBySession: [String: [HarnessWait]] = [:],
    inquiries: [HarnessInquiry] = [],
    inspectedSessionId: String? = nil,
    hasRunningTurn: Bool,
    queuedHumanInputs: [HarnessQueuedInput] = [],
    refusesSteering: Bool = false,
    actions: HarnessStreamActions = .none
  ) -> HarnessStreamModel {
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      cwd: "/Users/demo/github/orbe",
      sessions: sessions,
      entriesBySession: entriesBySession ?? ["s1": harnessLiveConversationEntries()],
      pendingBySession: pendingBySession,
      inquiries: inquiries,
      waitsBySession: waitsBySession,
      inspectedSessionId: inspectedSessionId,
      previewNow: designOpenedAt,
      previewTurnStartedAt: harnessPreviewTurnStartedAt,
      actions: actions
    )
    model.configurePreviewInteraction(
      isLive: true, hasRunningTurn: hasRunningTurn, queuedHumanInputs: queuedHumanInputs,
      refusesSteering: refusesSteering)
    return model
  }

  static func harnessLiveSession(
    _ id: String,
    seq: Int,
    kind: HarnessAgentKind = .claude,
    parentId: String? = nil,
    agent: String? = nil,
    model: String = "claude-opus-4-6",
    state: HarnessSessionState
  ) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: id, seq: seq, kind: kind, parentId: parentId, agent: agent,
      agentSource: agent == nil ? nil : .user, model: model, state: state)
  }

  static let harnessSampleQueuedInputs = [
    "完了後に docs/spec/agent/harness-stream.md の確認もお願いします。",
    "Dark / Light 両方の PNG を撮影して差分を確認してください。",
  ].map { HarnessQueuedInput($0) }

  static func harnessLiveRunningModel() -> HarnessStreamModel {
    harnessLiveStageModel(
      sessions: [harnessLiveSession("s1", seq: 1, state: .working)],
      entriesBySession: [
        "s1": harnessLiveConversationEntries() + [
          .tool(
            HarnessToolEntry(
              id: "t-read", title: "HarnessComposerCardTests.swift", kind: "read",
              status: .completed, content: [], output: "final class HarnessComposerCardTests"))
        ]
      ],
      pendingBySession: ["s1": harnessLiveRunningToolPending()],
      hasRunningTurn: true,
      queuedHumanInputs: harnessSampleQueuedInputs)
  }

  static func harnessLiveRunningToolPending() -> [HarnessPendingEntry] {
    [
      .thought(text: "テスト対象のフォーカス調停と描画分離の境界を確認する。"),
      .tool(
        HarnessToolEntry(
          id: "t-run", title: "swift test --filter HarnessComposerCardTests", kind: "execute",
          status: .inProgress, content: [], output: "Building for debugging...")),
    ]
  }

  static func harnessLiveStreamingPending() -> [HarnessPendingEntry] {
    [
      .tool(
        HarnessToolEntry(
          id: "t-done", title: "swift test --filter HarnessComposerCardTests", kind: "execute",
          status: .completed, content: [], output: "Executed 6 tests, with 0 failures")),
      .message(
        text: "テストはすべて通過しました。確認待ちの到着時は、下書きが空なら入力欄を畳み、"
          + "入力欄に焦点があればホスト面へ退避して、打鍵が承認として扱われないようにしています"),
    ]
  }

  static func harnessLiveWaitingChildrenModel() -> HarnessStreamModel {
    harnessLiveStageModel(
      sessions: harnessLiveParallelSessions(parentState: .waitingChild),
      pendingBySession: harnessLiveParallelChildPending(),
      waitsBySession: ["s1": [.child("s2"), .child("s3")]],
      hasRunningTurn: true)
  }

  static func harnessLiveParallelSessions(
    parentState: HarnessSessionState
  ) -> [HarnessStreamSessionSummary] {
    [
      harnessLiveSession("s1", seq: 1, state: parentState),
      harnessLiveSession(
        "s2", seq: 2, kind: .codex, parentId: "s1", agent: "reviewer", model: "gpt-5.4-codex",
        state: .working),
      harnessLiveSession("s3", seq: 3, parentId: "s1", agent: "spec-reviewer", state: .working),
    ]
  }

  static func harnessLiveParallelChildPending() -> [String: [HarnessPendingEntry]] {
    [
      "s2": [
        .tool(
          HarnessToolEntry(
            id: "t-s2", title: "Sources/Orbe/Features/Harness/StreamUI", kind: "read",
            status: .inProgress, content: [], output: ""))
      ],
      "s3": [
        .tool(
          HarnessToolEntry(
            id: "t-s3", title: "rg pendingComposerFocus", kind: "search",
            status: .inProgress, content: [], output: ""))
      ],
    ]
  }

  static func harnessInquiryPermissionExpandedModel() -> HarnessStreamModel {
    let model = makeLiveStreamModel(inquiries: [], hasRunningTurn: true)
    model.composer.updateDraftFromUser("許可後に差分のテストも追加してください")
    model.inquiries = [harnessSamplePermissionInquiry()]
    model.syncRuntimeSnapshot()
    return model
  }

  static func harnessBreadcrumbStatesModel() -> HarnessStreamModel {
    let entries: [HarnessEntry] = [
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .human, summary: "仕様照合", shown: "仕様書とテストの対応を確認してください")
      ]),
      .message(text: "`docs/spec/agent/harness-stream.md` の確認待ち規則とテストの対応を照合しています。"),
      .outcome(.cancelled(cause: .interrupt)),
    ]
    return harnessLiveStageModel(
      sessions: [
        harnessLiveSession("s1", seq: 1, state: .working),
        harnessLiveSession(
          "s2", seq: 2, kind: .agy, parentId: "s1", agent: "plan", model: "gemini-3-pro",
          state: .waitingChild),
        harnessLiveSession(
          "s3", seq: 3, kind: .codex, parentId: "s2", agent: "spec-check",
          model: "gpt-5.4-codex", state: .cancelled),
      ],
      entriesBySession: ["s1": harnessLiveConversationEntries(), "s3": entries],
      inspectedSessionId: "s3",
      hasRunningTurn: true)
  }

  static func harnessBreadcrumbDuplicateModel(longAgents: Bool = false) -> HarnessStreamModel {
    let agent = longAgents ? "architecture-reviewer-primary" : "reviewer"
    let model = longAgents ? "claude-sonnet-4-6-extended" : "claude-sonnet-4-6"
    let entries: [HarnessEntry] = [
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .fromParent, summary: "重複エージェントのレビュー", shown: "境界値と狭幅レイアウトを点検してください")
      ]),
      .message(text: "重複するエージェント名の直後に控えめな ID を添え、狭幅ではエージェント名から省略します。"),
    ]
    return harnessLiveStageModel(
      sessions: [
        harnessLiveSession("s1", seq: 1, state: .working),
        harnessLiveSession(
          "s2", seq: 2, kind: .codex, parentId: "s1", agent: agent, model: "gpt-5.4",
          state: .waitingChild),
        harnessLiveSession(
          "s3", seq: 3, kind: .claude, parentId: "s2", agent: agent, model: model,
          state: .working),
      ],
      entriesBySession: ["s1": harnessLiveConversationEntries(), "s3": entries],
      inspectedSessionId: "s3",
      hasRunningTurn: true)
  }

  static func harnessLiveConversationEntries() -> [HarnessEntry] {
    [
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .human, summary: "確認待ちの誤承認防止",
          shown: "確認待ちが届いた瞬間の誤承認を防ぎ、入力欄とライブ表示を 1 枚のカードにまとめてください")
      ]),
      .message(
        text: """
          入力欄・確認カード・ライブ表示を浮遊コンポーザーカード 1 枚へ統合します。
          - 確認待ちの到着時は、空の入力欄を畳んでホスト面へ退避します。
          - 稼働中はカード上端にフェーズ・詳細・経過秒をまとめて表示します。
          """),
      .outcome(
        .completed(
          waits: [], reportedTo: nil, held: false,
          meta: HarnessTurnMeta(kind: .claude, model: "claude-opus-4-6", durationMs: 48_300))),
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .skill, summary: "/ship", shown: "/ship テストを追加して撮影まで進めてください")
      ]),
    ]
  }

  static func harnessLiveCompletedEntries() -> [HarnessEntry] {
    harnessLiveConversationEntries() + [
      .message(
        text: """
          テストを追加し、Dark / Light の撮影まで完了しました。
          - 確認待ち到着時の折りたたみと遅延着地をコア単体テストで固定しました。
          """),
      .outcome(
        .completed(
          waits: [], reportedTo: nil, held: false,
          meta: HarnessTurnMeta(kind: .claude, model: "claude-opus-4-6", durationMs: 134_600))),
    ]
  }
}
