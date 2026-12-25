import Foundation

@testable import Orbe

/// ハーネス単一ストリーム UI の gallery / flow 撮影用 fixture（本物のドメイン型のみで構成する）。
@MainActor
extension DesignSceneFixtures {
  private static let sampleOldDiff = """
    func resolveSkills(from sources: [SkillSource]) throws -> SkillCatalog {
      let list = try readSkills(at: sources[0].url)
      return SkillCatalog(skills: list)
    }
    """

  private static let sampleNewDiff = """
    func resolveSkills(from sources: [SkillSource]) throws -> SkillCatalog {
      var byName: [String: ResolvedSkill] = [:]
      for source in sources where source.isTrusted {
        for skill in try readSkills(at: source.url) {
          byName[skill.name] = ResolvedSkill(skill, overrides: byName[skill.name])
        }
      }
      return SkillCatalog(byName: byName)
    }
    """

  /// 撮影の固定時刻に対するターン開始時刻（経過秒を `0:14` で静止描画する）。
  static let harnessPreviewTurnStartedAt = designOpenedAt.addingTimeInterval(-14)

  static func harnessSampleSessions() -> [HarnessStreamSessionSummary] {
    [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-6", state: .working),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .agy, parentId: "s1", role: "plan", roleSource: .repository,
        model: "gemini-3-pro", state: .done),
      HarnessStreamSessionSummary(
        id: "s3", seq: 3, kind: .codex, parentId: "s1", role: "reviewer", roleSource: .user,
        model: "gpt-5.4-codex", state: .done),
      HarnessStreamSessionSummary(
        id: "s4", seq: 4, kind: .claude, parentId: "s1", role: "spec-reviewer", roleSource: .user,
        model: "claude-opus-4-6", state: .working),
      HarnessStreamSessionSummary(
        id: "s5", seq: 5, kind: .claude, parentId: "s1", role: "implement", roleSource: .user,
        model: "claude-opus-4-6", state: .permission),
      HarnessStreamSessionSummary(
        id: "s6", seq: 6, kind: .claude, parentId: "s2", role: "spec-check", roleSource: .user,
        model: "claude-sonnet-4-6", state: .done),
    ]
  }

  static func harnessRichStreamModel(
    inspectedSessionId: String? = nil,
    expandAllLogs: Bool = false,
    usageStore: HarnessUsageStore? = nil
  ) -> HarnessStreamModel {
    let sessions = harnessSampleSessions()
    let entriesBySession: [String: [HarnessEntry]] = [
      "s1": harnessRootEntries(),
      "s2": harnessPlanChildEntries(),
      "s3": harnessReviewerChildEntries(),
      "s4": harnessSpecReviewerChildEntries(),
      "s5": harnessImplementChildEntries(),
      "s6": harnessGrandchildEntries(),
    ]
    let pendingBySession: [String: [HarnessPendingEntry]] = [
      "s1": [
        .tool(
          HarnessToolEntry(
            id: "t-live", title: "swift test --filter HarnessStream", kind: "execute",
            status: .inProgress, content: [], output: "Building for debugging...")),
        .message(text: "`s4` の仕様照合と並列テストの完了を待っています…"),
      ]
    ]
    let activeGroups: [String: [HarnessGroupTracker.GroupSnapshot]] = [
      "s1": [
        HarnessGroupTracker.GroupSnapshot(
          parentId: "s1", name: "reviewers", isOpen: false,
          members: ["s3", "s4"], pendingMembers: ["s4"])
      ]
    ]
    return HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      cwd: "/Users/demo/github/orbe",
      sessions: sessions,
      entriesBySession: entriesBySession,
      pendingBySession: pendingBySession,
      activeGroupsByParent: activeGroups,
      inspectedSessionId: inspectedSessionId,
      expandAllLogs: expandAllLogs,
      previewNow: designOpenedAt,
      previewTurnStartedAt: harnessPreviewTurnStartedAt,
      usageStore: usageStore,
      workingLocation: harnessWorkingLocation()
    )
  }

  static func harnessMultiTurnModel() -> HarnessStreamModel {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-6", state: .idle)
    ]
    var entries: [HarnessEntry] = []
    for turn in 1...4 {
      entries.append(
        .delivered(items: [
          HarnessDeliveredItem(
            kind: .human, summary: "ターン \(turn) の依頼",
            shown: "ターン \(turn): ストリーム設計の境界条件とテスト観点を整理してください。")
        ]))
      entries.append(.thought(text: "ターン \(turn) の観点を検証しています。"))
      entries.append(
        .message(
          text: """
            ターン **\(turn)** の確認結果です。
            - 確定履歴と進行中出力を単一表示列（`displayedItems`）へ継ぎ合わせます。
            - ターンジャンプは最上可視アイテムの所属ターン番号から O(1) で算出します。
            - 折りたたみ開閉後も画面外座標の陳腐化は起きません。

            ```swift
            let target = HarnessTurnNavigator.nextTarget(
              direction: .previous,
              turnAnchorIDs: anchorIDs,
              topVisibleItem: topVisible,
              lastJumpedIndex: nil
            )
            ```
            """))
    }
    return HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      cwd: "/Users/demo/github/orbe",
      sessions: sessions,
      entriesBySession: ["s1": entries]
    )
  }

  /// 0 ターン目ドラフトの環境（`available` の CLI だけ導入済み）。
  static func harnessDraftEnvironment(available: Set<HarnessAgentKind>)
    -> HarnessDraftEnvironment
  {
    HarnessDraftEnvironment(
      adapterStatuses: Dictionary(
        uniqueKeysWithValues: HarnessAgentKind.allCases.map {
          ($0, harnessAdapterStatus($0, available: available.contains($0)))
        }))
  }

  /// 0 ターン目ドラフトの表示内容（環境は `harnessDraftEnvironment(available:)`）。
  static func harnessDraftPresentation(
    kind: HarnessAgentKind?,
    model: String? = nil,
    available: Set<HarnessAgentKind>
  ) -> HarnessDraftPresentation {
    HarnessDraftPresentation(
      draft: HarnessDraftConfig(kind: kind, model: model),
      environment: harnessDraftEnvironment(available: available))
  }

  /// 0 ターン目ドラフト画面（中央の見出し・カード・Usage フッター帯）。
  static func harnessDraftModel(
    kind: HarnessAgentKind? = .claude,
    available: Set<HarnessAgentKind> = Set(HarnessAgentKind.allCases),
    usageStore: HarnessUsageStore? = nil,
    stashItems: [HarnessStashItem] = [],
    actions: HarnessStreamActions = .none
  ) -> HarnessStreamModel {
    HarnessStreamModel.preview(
      screenMode: .draft(banner: nil), cwd: "/Users/demo/github/orbe", previewNow: designOpenedAt,
      usageStore: usageStore ?? harnessPreviewUsageStore(),
      workingLocation: harnessWorkingLocation(),
      fresh: .init(presentation: harnessDraftPresentation(kind: kind, available: available)),
      stashItems: stashItems, actions: actions)
  }

  /// 未導入の CLI を選択中の 0 ターン目ドラフト（フッター帯の下に 1 行案内）。
  static func harnessDraftUninstalledCLIModel(_ kind: HarnessAgentKind = .codex)
    -> HarnessStreamModel
  {
    harnessDraftModel(kind: kind, available: Set(HarnessAgentKind.allCases).subtracting([kind]))
  }

  /// 全 CLI 未導入で初回送信に失敗した画面（3 操作の失敗バナーと、入力欄へ戻した未送信の初回入力）。
  static func harnessFreshConnectFailedModel() -> HarnessStreamModel {
    let banner = HarnessStreamBanner(
      tone: .warning, isConnecting: false, message: .adapterError(.noAdapterInstalled),
      primaryAction: .configureAdapter(nil), secondaryActions: [.retryFreshSubmit],
      dismissAction: .returnToDraft)
    return HarnessStreamModel.preview(
      screenMode: .stream(banner: banner), cwd: "/Users/demo/github/orbe",
      previewNow: designOpenedAt, usageStore: harnessPreviewUsageStore(),
      workingLocation: harnessWorkingLocation(),
      fresh: .init(
        presentation: harnessDraftPresentation(kind: nil, available: []),
        isFailure: true,
        composerDraft: "スキルカタログの信頼境界を確認してください。")
    )
  }

  /// 初回送信直後の接続中（仮の発話カード・末尾進行中 1 行・停止ボタン）。
  static func harnessFreshConnectingModel() -> HarnessStreamModel {
    HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/github/orbe",
      previewNow: designOpenedAt, usageStore: harnessPreviewUsageStore(),
      workingLocation: harnessWorkingLocation(),
      fresh: .init(
        presentation: harnessDraftPresentation(
          kind: .claude, available: Set(HarnessAgentKind.allCases)),
        isConnecting: true,
        pendingFirstInput: .composer("単一ストリーム UI の設計案を確認してください。"),
        connectingStartedAt: harnessPreviewTurnStartedAt)
    )
  }

  static func harnessSavedResumeFailedModel() -> HarnessStreamModel {
    harnessDisconnectedModel(
      .danger,
      .formatString(.harnessBannerResumeFailed, "ACP 実行ファイルが見つかりません: claude-agent-acp"),
      .retryConnect)
  }

  /// 会話を動かしていたフォルダが無い会話（長いパス）。
  static func harnessSavedFolderMissingModel() -> HarnessStreamModel {
    harnessDisconnectedModel(
      .neutral,
      .formatString(
        .harnessBannerSavedFolderMissing,
        "~/github/orbe-worktrees/nightly-dependency-updates-and-release-notes-20261225-0300"),
      .reconnect)
  }

  static func harnessFatalWithSnapshotModel() -> HarnessStreamModel {
    harnessDisconnectedModel(.danger, .raw("ACP プロセス終了（終了コード: 137）"), .reconnect)
  }

  private static func harnessDisconnectedModel(
    _ tone: HarnessStreamBanner.Tone, _ message: HarnessDisplayText,
    _ action: HarnessStreamBanner.Action
  ) -> HarnessStreamModel {
    HarnessStreamModel.preview(
      screenMode: .stream(
        banner: HarnessStreamBanner(
          tone: tone, isConnecting: false, message: message, primaryAction: action,
          secondaryActions: [])),
      cwd: "/Users/demo/github/orbe",
      sessions: harnessSampleSessions(),
      entriesBySession: ["s1": harnessRootEntries()]
    )
  }

  static func harnessUnavailableModel() -> HarnessStreamModel {
    HarnessStreamModel.preview(
      screenMode: .statePanel(
        .unavailable(.databaseUnavailable("データベースが別プロセスによりロックされています。")))
    )
  }

  private static func harnessRootEntries() -> [HarnessEntry] {
    harnessRootPlanningEntries() + harnessRootExecutionEntries()
  }

  private static func harnessRootPlanningEntries() -> [HarnessEntry] {
    [
      .connected(
        HarnessConnectedEntry(
          resumed: false, agent: "claude-agent-acp", version: "0.9.1", role: nil, roleSource: nil,
          systemPromptDelivery: .standard,
          tools: ["Skill", "Agent", "ListModels", "AskParent", "AskUserQuestion"],
          model: "claude-opus-4-6")),
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .skill, summary: "/ship",
          shown: "/ship スキル階層（ユーザー < リポジトリ）とローカル指示解決器を追加する")
      ]),
      .skillAccepted(skill: "ship", args: "スキル階層とローカル指示解決器"),
      .thought(text: "調査と計画は role: plan（agy / gemini-3-pro）へ委譲し、承認後に実装へ進みます。"),
      .agentStarted(
        HarnessAgentStartedEntry(
          child: "s2", childKind: .agy, role: "plan", roleSource: .repository, skill: "plan",
          group: nil, model: "gemini-3-pro", assigned: true)),
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .childDone, summary: "s2（plan）完了",
          shown: "SkillCatalog と InstructionResolver の 2 モジュール構成へ分離する計画を作成しました。")
      ]),
      .message(
        text: """
          計画書を 2 モジュール構成でまとめました。
          - `SkillCatalog`: ユーザー < リポジトリの後勝ち解決（未信頼は除外）
          - `InstructionResolver`: **git common dir** 紐づけで全 worktree 共有
          """),
    ]
  }

  private static func harnessRootExecutionEntries() -> [HarnessEntry] {
    [
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .human, summary: "その構成で実装を進めてください。",
          shown: "その構成で実装を進めてください。未信頼スキルは読み込まないでください。")
      ]),
      .tool(
        HarnessToolEntry(
          id: "t-edit-1", title: "SkillCatalog.swift", kind: "edit", status: .completed,
          content: [
            .diff(
              path: "Sources/Orbe/Features/Harness/SkillCatalog.swift",
              oldText: sampleOldDiff, newText: sampleNewDiff)
          ],
          output: "")),
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .childQuestion, summary: "s5（implement）からの質問",
          shown: "リポジトリ内の CLAUDE.md を codex / agy にも補完すべきですか。")
      ]),
      .agentStarted(
        HarnessAgentStartedEntry(
          child: "s3", childKind: .codex, role: "reviewer", roleSource: .user, skill: nil,
          group: "reviewers", model: "gpt-5.4-codex", assigned: true)),
      .agentStarted(
        HarnessAgentStartedEntry(
          child: "s4", childKind: .claude, role: "spec-reviewer", roleSource: .user, skill: nil,
          group: "reviewers", model: "claude-opus-4-6", assigned: false)),
      .model(
        HarnessModelEntry(
          result: .switched, requested: "claude-opus-4-6", current: "claude-opus-4-6",
          options: [], error: nil)),
    ]
  }

  private static func harnessPlanChildEntries() -> [HarnessEntry] {
    [
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .fromParent, summary: "スキルカタログの計画作成",
          shown: "2 層スキルカタログと InstructionResolver の設計計画を作成してください。")
      ]),
      .skillAccepted(skill: "plan", args: nil),
      .agentStarted(
        HarnessAgentStartedEntry(
          child: "s6", childKind: .claude, role: "spec-check", roleSource: .user, skill: nil,
          group: nil, model: "claude-sonnet-4-6", assigned: true)),
      .message(
        text: """
          計画書を作成しました。
          - `SkillCatalog`: SHA-256 ダイジェスト照合で信頼済みのみ有効化
          - `InstructionResolver`: `git common dir` 単位で共有
          """),
      .released(exited: false),
    ]
  }

  private static func harnessReviewerChildEntries() -> [HarnessEntry] {
    [
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .fromParent, summary: "境界条件のレビュー",
          shown: "境界条件と重複上書きの整合性を確認してください。")
      ]),
      .message(text: "- **重要**: symlink worktree で `repoCommonDir` を正規化してください。"),
    ]
  }

  private static func harnessSpecReviewerChildEntries() -> [HarnessEntry] {
    [
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .fromParent, summary: "仕様書との照合",
          shown: "docs/spec/ との整合を確認してください。")
      ]),
      .message(text: "`workspace.md` の設定継承規則と `InstructionResolver` の順序を照合しています…"),
    ]
  }

  private static func harnessImplementChildEntries() -> [HarnessEntry] {
    [
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .fromParent, summary: "実装とテスト実行",
          shown: "SkillCatalog と InstructionResolver を実装してください。")
      ]),
      .askParentAccepted(question: "リポジトリ内の CLAUDE.md を codex / agy にも補完すべきですか。"),
    ]
  }

  private static func harnessGrandchildEntries() -> [HarnessEntry] {
    [
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .fromParent, summary: "仕様書下書きの点検",
          shown: "docs/spec/agent/harness-stream.md の下書きを点検してください。")
      ]),
      .message(
        text: "表現の曖昧な箇所を整理し、用語を既存仕様へ統一しました。相対リンク切れはありません。"),
      .released(exited: false),
    ]
  }
}
