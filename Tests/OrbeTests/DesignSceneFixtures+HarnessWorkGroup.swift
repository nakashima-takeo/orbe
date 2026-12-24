import Foundation

@testable import Orbe

/// 作業まとめ行（完了済みの複数ステップ・失敗バッジ・思考のみ・委譲ロール併記と展開ステップ行）の撮影用フィクスチャ。
extension DesignSceneFixtures {
  /// 追加・削除・文脈・省略行・表示幅を超える長い行を含み、省略行の前後で行番号の桁数が変わる差分。
  static let harnessDiffSample: (old: String, new: String) = {
    var old = (1...106).map { "  static let row\($0) = HarnessStreamRow(index: \($0))" }
    var new = old
    old[95] = "  let kind: Kind"
    new[95] =
      "  let kind: Kind = .assistantMessage(blocks: HarnessMarkdown.blocks(text), copySource: text)"
      + "  // 確定した回答だけが原文を持つ"
    old[102] = "  let isTurnAnchor: Bool"
    new[102] = "  let isTurnAnchor = false"
    new.insert("  let turnIndex: Int?", at: 103)
    return (old.joined(separator: "\n") + "\n", new.joined(separator: "\n") + "\n")
  }()

  /// 4 ターンの会話。最終ターンは確定済みステップが作業まとめ行へ畳まれ、進行中ツールは末尾進行中 1 行へ表示される。
  static func harnessWorkGroupModel() -> HarnessStreamModel {
    harnessLiveStageModel(
      sessions: [
        harnessLiveSession("s1", seq: 1, state: .working),
        harnessLiveSession(
          "s2", seq: 2, kind: .codex, parentId: "s1", role: "reviewer", model: "gpt-5.4-codex",
          state: .done),
      ],
      entriesBySession: [
        "s1": harnessWorkGroupEntries(runningTurn: harnessWorkGroupRunningSteps())
      ],
      pendingBySession: [
        "s1": [.tool(harnessWorkGroupBashTool(id: "t4-bash", status: .inProgress))]
      ],
      hasRunningTurn: true)
  }

  /// 実行中ターンを 1 段進める（進行中の Bash が確定し、次の Edit が進行中になる）。実エンジンと同じ順序で
  /// 確定追記・進行中変更・ライブ進捗を通知し、展開状態の維持を撮る。
  static func advanceHarnessWorkGroupRunningTurn(_ model: HarnessStreamModel) {
    guard let source = model.previewSource else { return }
    let runningSteps =
      harnessWorkGroupRunningSteps() + [
        .tool(harnessWorkGroupBashTool(id: "t4-bash", status: .completed))
      ]
    let nextTool = harnessWorkGroupEditTool(
      id: "t4-edit-2", path: "docs/design/tokens.json", status: .inProgress)
    var next = HarnessStreamModel.PreviewSource(
      screenMode: source.screenMode, cwd: source.cwd, sessions: source.sessions,
      entriesBySession: ["s1": harnessWorkGroupEntries(runningTurn: runningSteps)],
      pendingBySession: ["s1": [.tool(nextTool)]],
      activeGroupsByParent: source.activeGroupsByParent, inquiries: source.inquiries,
      waitsBySession: source.waitsBySession)
    next.isLiveOverride = source.isLiveOverride
    next.hasRunningTurn = source.hasRunningTurn
    next.previewNow = source.previewNow
    next.previewTurnStartedAt = source.previewTurnStartedAt
    model.previewSource = next
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    model.handleBodyChange(
      .hubEvent(
        .liveProgressChanged(
          HarnessSessionLiveProgress(
            sessionId: "s1", phase: .runningTool, tool: nextTool.liveDetail,
            turnStartedAt: source.previewTurnStartedAt))))
  }

  private static func harnessWorkGroupEntries(runningTurn: [HarnessEntry]) -> [HarnessEntry] {
    harnessWorkGroupFirstTurn() + harnessWorkGroupSecondTurn() + harnessWorkGroupThirdTurn()
      + [harnessWorkGroupHuman("spec とデザイントークンも現状に合わせて更新してください。")] + runningTurn
  }

  private static func harnessWorkGroupFirstTurn() -> [HarnessEntry] {
    [
      harnessWorkGroupHuman("ツール呼び出しと思考を既定で 1 行へ畳んでください。"),
      .thought(
        text: "確定と進行中の表示列を 1 本へ統合する必要がある。\nグループ ID は正規化確定インデックスで安定させる。"),
      .tool(
        HarnessToolEntry(
          id: "t1-read-1", title: "HarnessStreamEntryMapper.swift", kind: "read",
          status: .completed, content: [], output: "enum HarnessStreamEntryMapper { … }")),
      .tool(
        HarnessToolEntry(
          id: "t1-read-2", title: "HarnessStreamModel+Projection.swift", kind: "read",
          status: .completed, content: [], output: "func rebuildDisplayedItems() { … }")),
      .tool(
        harnessWorkGroupEditTool(
          id: "t1-edit", path: "Sources/Orbe/Features/Harness/StreamUI/HarnessWorkGroup.swift",
          status: .completed)),
      .tool(harnessWorkGroupBashTool(id: "t1-bash", status: .completed)),
      .message(text: "連続する作業ステップを `HarnessWorkGroup` へ畳み、まとめ行から 2 段で開けるようにしました。"),
      harnessWorkGroupTurnMeta(durationMs: 62_400),
    ]
  }

  private static func harnessWorkGroupSecondTurn() -> [HarnessEntry] {
    [
      harnessWorkGroupHuman("テストを追加して、レビューも依頼してください。"),
      .tool(
        harnessWorkGroupEditTool(
          id: "t2-edit", path: "Tests/OrbeTests/HarnessWorkGroupTests.swift", status: .completed)),
      .tool(
        HarnessToolEntry(
          id: "t2-test-1", title: "swift test --filter HarnessWorkGroupTests", kind: "execute",
          status: .failed, content: [],
          output: "error: XCTAssertEqual failed: (\"wg-3\") is not equal to (\"wg-4\")")),
      .tool(
        HarnessToolEntry(
          id: "t2-test-2", title: "swift test --filter HarnessWorkGroupTests", kind: "execute",
          status: .completed, content: [], output: "Executed 8 tests, with 0 failures")),
      .agentStarted(
        HarnessAgentStartedEntry(
          child: "s2", childKind: .codex, role: "reviewer", roleSource: .user, skill: nil,
          group: nil, model: "gpt-5.4-codex", assigned: true)),
      .message(text: "失敗した 1 件を直してテストを通し、`s2` へレビューを依頼しました。"),
      harnessWorkGroupTurnMeta(durationMs: 95_100),
    ]
  }

  private static func harnessWorkGroupThirdTurn() -> [HarnessEntry] {
    [
      harnessWorkGroupHuman("付随記録の扱いは妥当ですか。"),
      .thought(text: "自動許可を同格に数えると、Allow all の下でステップ数が倍になる。"),
      .thought(text: "実作業がある区間だけ吸収し、単独のときは 1 行ログのまま出すのが一貫する。"),
      .message(text: "妥当です。実作業を伴う区間だけ付随記録として吸収し、ステップ数には数えません。"),
      harnessWorkGroupTurnMeta(durationMs: 8_700),
    ]
  }

  private static func harnessWorkGroupRunningSteps() -> [HarnessEntry] {
    [
      .tool(
        HarnessToolEntry(
          id: "t4-read", title: "docs/spec/agent/harness-stream.md", kind: "read",
          status: .completed, content: [], output: "# ハーネス単一ストリーム UI")),
      .autoApproved(title: "Edit docs/spec/agent/harness-stream.md"),
      .tool(
        harnessWorkGroupEditTool(
          id: "t4-edit", path: "docs/spec/agent/harness-stream.md", status: .completed)),
    ]
  }

  private static func harnessWorkGroupHuman(_ text: String) -> HarnessEntry {
    .delivered(items: [HarnessDeliveredItem(kind: .human, summary: text, shown: text)])
  }

  private static func harnessWorkGroupTurnMeta(durationMs: Int) -> HarnessEntry {
    .outcome(
      .completed(
        waits: [], reportedTo: nil, held: false,
        meta: HarnessTurnMeta(kind: .claude, model: "claude-opus-4-6", durationMs: durationMs)))
  }

  private static func harnessWorkGroupEditTool(
    id: String, path: String, status: HarnessToolEntryStatus
  ) -> HarnessToolEntry {
    HarnessToolEntry(
      id: id, title: (path as NSString).lastPathComponent, kind: "edit", status: status,
      content: [
        .diff(
          path: path,
          oldText: harnessDiffSample.old,
          newText: harnessDiffSample.new)
      ],
      output: "")
  }

  private static func harnessWorkGroupBashTool(
    id: String, status: HarnessToolEntryStatus
  ) -> HarnessToolEntry {
    HarnessToolEntry(
      id: id, title: "swift build --build-tests", kind: "execute", status: status, content: [],
      output: status == .completed
        ? "Build complete! (42.18s)" : "Compiling Orbe HarnessWorkGroup.swift")
  }
}
