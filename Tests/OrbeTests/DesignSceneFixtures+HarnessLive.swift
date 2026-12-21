import Foundation

@testable import Orbe

/// 浮遊コンポーザーカードのライブ表示・確認待ち展開・パンくず表示の撮影用フィクスチャ。
extension DesignSceneFixtures {
  /// ライブ表示の撮影用に、セッション・進行中出力・待ち条件・問い合わせを差し替えた稼働中モデルを作る。
  static func harnessLiveStageModel(
    sessions: [HarnessStreamSessionSummary],
    entriesBySession: [String: [HarnessEntry]]? = nil,
    pendingBySession: [String: [HarnessPendingEntry]] = [:],
    waitsBySession: [String: [HarnessWait]] = [:],
    inquiries: [HarnessInquiry] = [],
    inspectedSessionId: String? = nil,
    hasRunningTurn: Bool,
    queuedHumanInputs: [String] = []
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
      previewTurnStartedAt: harnessPreviewTurnStartedAt
    )
    model.configurePreviewInteraction(
      isLive: true, hasRunningTurn: hasRunningTurn, queuedHumanInputs: queuedHumanInputs)
    return model
  }

  static func harnessLiveSession(
    _ id: String,
    seq: Int,
    kind: HarnessAgentKind = .claude,
    parentId: String? = nil,
    role: String? = nil,
    model: String = "claude-opus-4-6",
    state: HarnessSessionState,
    isConnected: Bool = true
  ) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: id, seq: seq, kind: kind, parentId: parentId, role: role,
      roleSource: role == nil ? nil : .user, model: model, state: state,
      isConnected: isConnected)
  }

  static let harnessSampleQueuedInputs = [
    "完了後に docs/spec/agent/harness-stream.md の確認もお願いします。",
    "Dark / Light 両方の PNG を撮影して差分を確認してください。",
  ]

  /// 表示中セッションがツールを実行中で、予約入力 2 件を伴う稼働中の画面。確定済みの Read は
  /// 完了済み作業まとめ行へ、実行中ツールはストリーム末尾の進行中 1 行へ表示する。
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

  /// 表示中の親が並列子 2 件の完了を待ち、子がそれぞれ別のツールを実行中の画面。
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
        "s2", seq: 2, kind: .codex, parentId: "s1", role: "reviewer", model: "gpt-5.4-codex",
        state: .working),
      harnessLiveSession("s3", seq: 3, parentId: "s1", role: "spec-reviewer", state: .working),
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

  /// 許可要求の確認カードの下に、下書き入りの最小入力欄が残っている画面。
  static func harnessInquiryPermissionExpandedModel() -> HarnessStreamModel {
    let model = makeLiveStreamModel(
      inquiries: [harnessSamplePermissionInquiry()], hasRunningTurn: true)
    model.insertIntoComposer("許可後に差分のテストも追加してください")
    return model
  }

  /// 中断した孫セッションを閲覧するパンくず表示の画面。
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
          "s2", seq: 2, kind: .agy, parentId: "s1", role: "plan", model: "gemini-3-pro",
          state: .waitingChild),
        harnessLiveSession(
          "s3", seq: 3, kind: .codex, parentId: "s2", role: "spec-check",
          model: "gpt-5.4-codex", state: .cancelled, isConnected: false),
      ],
      entriesBySession: ["s1": harnessLiveConversationEntries(), "s3": entries],
      inspectedSessionId: "s3",
      hasRunningTurn: true)
  }

  /// 会話内に同一役割が重複するパンくず表示の画面（標準幅と 470pt 狭幅の長名省略確認用）。
  static func harnessBreadcrumbDuplicateModel(longRoles: Bool = false) -> HarnessStreamModel {
    let role = longRoles ? "architecture-reviewer-primary" : "reviewer"
    let model = longRoles ? "claude-sonnet-4-6-extended" : "claude-sonnet-4-6"
    let entries: [HarnessEntry] = [
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .fromParent, summary: "重複役割のレビュー", shown: "境界値と狭幅レイアウトを点検してください")
      ]),
      .message(text: "重複する役割名の直後に控えめな ID を添え、狭幅では役割名から省略します。"),
    ]
    return harnessLiveStageModel(
      sessions: [
        harnessLiveSession("s1", seq: 1, state: .working),
        harnessLiveSession(
          "s2", seq: 2, kind: .codex, parentId: "s1", role: role, model: "gpt-5.4",
          state: .waitingChild),
        harnessLiveSession(
          "s3", seq: 3, kind: .claude, parentId: "s2", role: role, model: model,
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

  /// 2 ターン目まで着地し、末尾に完了メタ行が付いた会話。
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
