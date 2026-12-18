import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 作業ステップ（ツール・思考・孤立遅延差分・スキル受付）の作業グループ集約、付随記録（自動許可）の吸収範囲、
/// 構造イベントによる分断、確定末尾と進行中先頭の合成と ID 採番を守る。
///
/// 壊れると何が起きるか。ツール呼び出しが 1 件ずつ縦に並び会話が読めなくなる。`Agent` 起動や承認ポリシー切替が
/// まとめ行に埋もれる。`Allow all` でステップ数が倍に数えられる。実行中ターンで確定済みと進行中のステップが
/// 別グループに割れたり、確定のたびにグループ ID が変わって手動展開が閉じたりする。
@MainActor
final class HarnessStreamWorkGroupTests: OrbeTestCase {
  /// 連続する実作業ステップは 1 グループへ集約され、内訳（初出順）・合計 diff・失敗件数・思考のみ判定が一致する。
  func testConsecutiveWorkStepsFoldIntoOneGroupWithBreakdownDiffAndFailures() throws {
    let items = mapCommitted([
      human("直してください。"),
      .thought(text: "方針を検討"),
      .tool(tool("t1", kind: "read", output: "body")),
      .tool(tool("t2", kind: "edit", diff: ("a\nb\n", "a\nc\nd\n"))),
      .tool(tool("t3", kind: "execute", status: .failed, output: "error")),
      .tool(tool("t4", kind: "read", output: "body")),
      .toolContent(id: "t-orphan", title: "", content: [.text("遅延出力")]),
      .skillAccepted(skill: "ship", args: nil),
      .message(text: "直しました。"),
      human("思考だけ"),
      .thought(text: "一案"),
      .thought(text: "二案"),
      .message(text: "回答"),
    ])

    XCTAssertEqual(
      items.map(\.id), ["c-0-0", "wg-1", "c-8", "c-9-0", "wg-10", "c-12"],
      "連続する作業ステップは先頭の正規化確定インデックスを ID とする 1 グループになる")
    let group = try unwrapWorkGroup(items[1])
    XCTAssertEqual(
      group.steps.map(\.id),
      [
        "wg-1-thought-0", "wg-1-tool-t1", "wg-1-tool-t2", "wg-1-tool-t3", "wg-1-tool-t4",
        "wg-1-c-6", "wg-1-c-7",
      ])
    XCTAssertEqual(group.workStepCount, 7)
    XCTAssertEqual(
      group.breakdown.map(\.category), [.thought, .read, .edit, .execute, .tool, .skill],
      "内訳は初出順で決定論的に並ぶ")
    XCTAssertEqual(group.breakdown.first { $0.category == .read }?.count, 2)
    XCTAssertEqual(group.totalDiffStats, HarnessDiffStats(added: 2, removed: 1))
    XCTAssertEqual(group.failedCount, 1)
    XCTAssertFalse(group.isRunning)
    XCTAssertFalse(group.isThoughtOnly)

    let thoughts = try unwrapWorkGroup(items[4])
    XCTAssertTrue(thoughts.isThoughtOnly)
    XCTAssertEqual(thoughts.steps.map(\.id), ["wg-10-thought-0", "wg-10-thought-1"])
  }

  /// 自動許可は実作業 1 件以上の区間でだけ付随記録として吸収され、ステップ数と内訳に数えない。
  /// 実作業 0 件の区間（`Agent` 起動の直前など）では作業まとめ行にせず 1 行ログとして露出する。
  func testAutoApprovedIsAbsorbedOnlyAlongsidePrimaryWork() throws {
    let items = mapCommitted([
      human("編集してください。"),
      .autoApproved(title: "Edit A.swift"),
      .tool(tool("t1", kind: "edit", diff: ("a\n", "b\n"))),
      .autoApproved(title: "Bash swift build"),
      .tool(tool("t2", kind: "execute", output: "ok")),
      .message(text: "完了"),
      .autoApproved(title: "Agent worker"),
      agentStarted(),
    ])

    XCTAssertEqual(items.map(\.id), ["c-0-0", "wg-1", "c-5", "c-6", "c-7"])
    let group = try unwrapWorkGroup(items[1])
    XCTAssertEqual(group.steps.map(\.id), ["wg-1-c-1", "wg-1-tool-t1", "wg-1-c-3", "wg-1-tool-t2"])
    XCTAssertEqual(group.steps.map(\.isAuxiliary), [true, false, true, false])
    XCTAssertEqual(group.workStepCount, 2, "付随記録はステップ数に数えない")
    XCTAssertEqual(group.breakdown.map(\.category), [.edit, .execute])
    XCTAssertEqual(group.activeSummaryStep?.id, "wg-1-tool-t2", "要約は付随記録ではなく実作業ステップを示す")

    guard case .log(let lone) = items[3].kind else {
      return XCTFail("実作業のない自動許可は 1 行ログのまま露出する")
    }
    XCTAssertEqual(lone.id, "c-6")
  }

  /// 先行する進行中ツールが消えても（ハーネス専用ツールと判明した場合など）、進行中回答 ID と残存ステップ ID は変わらない。
  func testStreamingMessageAndRemainingStepIdsSurviveLeadingToolRemoval() throws {
    let committed = HarnessStreamEntryMapper.mapCommitted([human("依頼")], context: context())
    let before = HarnessStreamEntryMapper.composeDisplayedItems(
      committed: committed,
      pending: mapPending([
        .tool(tool("t-orbe", kind: "other", status: .inProgress)),
        .tool(tool("ta", kind: "read", status: .inProgress)), .message(text: "途中"),
      ]))
    let after = HarnessStreamEntryMapper.composeDisplayedItems(
      committed: committed,
      pending: mapPending([
        .tool(tool("ta", kind: "read", status: .inProgress)), .message(text: "途中"),
      ]))

    XCTAssertEqual(before.items.map(\.id), ["c-0-0", "wg-1", "p-message-0"])
    XCTAssertEqual(after.items.map(\.id), before.items.map(\.id))
    XCTAssertEqual(after.streamingMessageItemId, "p-message-0")
    XCTAssertEqual(try unwrapWorkGroup(after.items[1]).steps.map(\.id), ["wg-1-tool-ta"])
  }

  /// 構造イベントと非表示の通常完了は作業グループを分断し、初回接続と空の未配信は分断しない。
  func testStructuralEntriesSplitGroupsWhileInitialConnectAndEmptyUndeliveredDoNot() {
    for (label, entry) in structuralBoundaryEntries() {
      let groups = mapCommitted([
        .connected(connected(resumed: false)),
        .tool(tool("a", kind: "read", output: "x")),
        entry,
        .tool(tool("b", kind: "read", output: "y")),
      ]).workGroups
      XCTAssertEqual(groups.map(\.id), ["wg-1", "wg-3"], "\(label) で作業グループが分断される")
    }

    let transparent = mapCommitted([
      .connected(connected(resumed: false)),
      .tool(tool("a", kind: "read", output: "x")),
      .undelivered(items: []),
      .tool(tool("b", kind: "read", output: "y")),
    ])
    XCTAssertEqual(transparent.map(\.id), ["wg-1"], "初回接続・空の未配信は表示せず分断もしない")
    XCTAssertEqual(transparent.workGroups.first?.workStepCount, 2)

    let laterConnect = mapCommitted([
      .connected(connected(resumed: false)),
      .tool(tool("a", kind: "read", output: "x")),
      .connected(connected(resumed: false)),
      .tool(tool("b", kind: "read", output: "y")),
    ])
    XCTAssertEqual(laterConnect.workGroups.map(\.id), ["wg-1", "wg-3"], "2 回目以降の接続は分断する")
  }

  /// 確定末尾の作業区間と進行中先頭の作業区間は 1 グループへ合流し、確定側の ID を保つ。
  /// 進行中の回答を挟んだ後続の作業は独立グループになり、進行中アイテムは確定最終ターンの番号を持つ。
  func testComposeMergesCommittedTailWithPendingHeadUnderCommittedIds() throws {
    let committed = HarnessStreamEntryMapper.mapCommitted(
      [
        human("1 ターン目"), .message(text: "回答"), human("2 ターン目"),
        .tool(tool("t1", kind: "edit", diff: ("a\n", "b\n"))),
      ],
      context: context())
    let composed = HarnessStreamEntryMapper.composeDisplayedItems(
      committed: committed,
      pending: mapPending([
        .tool(tool("t2", kind: "execute", status: .inProgress)), .message(text: "途中"),
        .tool(tool("t3", kind: "read", status: .inProgress)),
      ]))

    XCTAssertEqual(
      composed.items.map(\.id), ["c-0-0", "c-1", "c-2-0", "wg-3", "p-message-0", "wg-p-2"])
    XCTAssertEqual(composed.streamingMessageItemId, nil, "末尾が作業区間ならキャレット対象の回答はない")
    let merged = try unwrapWorkGroup(composed.items[3])
    XCTAssertEqual(merged.steps.map(\.id), ["wg-3-tool-t1", "wg-3-tool-t2"])
    XCTAssertTrue(merged.isRunning)
    XCTAssertEqual(
      composed.items.suffix(3).map(\.turnIndex), [1, 1, 1], "進行中アイテムは確定最終ターンに属する")

    let afterMessage = HarnessStreamEntryMapper.composeDisplayedItems(
      committed: HarnessStreamEntryMapper.mapCommitted(
        [human("依頼"), .message(text: "回答")], context: context()),
      pending: mapPending([.tool(tool("t9", kind: "read", status: .inProgress))]))
    XCTAssertEqual(
      afterMessage.items.map(\.id), ["c-0-0", "c-1", "wg-2"],
      "確定末尾が作業でなければ、確定次インデックスで採番し確定後も同じ ID になる")
  }

  /// 確定末尾が自動許可だけの区間は 1 行ログだが、進行中の実作業が来ると同じ開始位置の ID で 1 グループへ合流する。
  func testTrailingAutoApprovedJoinsPendingWorkUnderItsStartIndex() throws {
    let committed = HarnessStreamEntryMapper.mapCommitted(
      [human("依頼"), .autoApproved(title: "Edit A.swift")], context: context())
    XCTAssertEqual(committed.items.map(\.id), ["c-0-0", "c-1"])

    let composed = HarnessStreamEntryMapper.composeDisplayedItems(
      committed: committed,
      pending: mapPending([.tool(tool("t1", kind: "edit", status: .inProgress))]))
    XCTAssertEqual(composed.items.map(\.id), ["c-0-0", "wg-1"], "単体ログを差し替えて 1 グループにする")
    let group = try unwrapWorkGroup(composed.items.last)
    XCTAssertEqual(group.steps.map(\.id), ["wg-1-c-1", "wg-1-tool-t1"])
    XCTAssertEqual(group.workStepCount, 1)

    let settled = HarnessStreamEntryMapper.mapCommitted(
      [
        human("依頼"), .autoApproved(title: "Edit A.swift"),
        .tool(tool("t1", kind: "edit", diff: ("a\n", "b\n"))),
      ],
      context: context())
    XCTAssertEqual(settled.items.map(\.id), ["c-0-0", "wg-1"], "確定後もグループ ID とステップ ID が変わらない")
    XCTAssertEqual(try unwrapWorkGroup(settled.items.last).steps.map(\.id), group.steps.map(\.id))
  }
}

extension HarnessStreamWorkGroupTests {
  func context() -> HarnessStreamEntryMapper.Context {
    HarnessStreamEntryMapper.Context(
      isRootSession: true,
      sessionsById: [
        "s1": HarnessStreamSessionSummary(
          id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
          model: "claude-opus-4-6", state: .working, isConnected: true)
      ],
      activeGroups: [],
      activeInquiries: [],
      sessionWaits: [],
      markdownBlocks: { PrCommentMarkdown.blocks($0, style: .harnessStream) },
      diffResult: { HarnessDiffBuilder.build(oldText: $0, newText: $1) }
    )
  }

  func mapCommitted(_ entries: [HarnessEntry]) -> [HarnessStreamItem] {
    HarnessStreamEntryMapper.mapCommitted(entries, context: context()).items
  }

  func mapPending(
    _ entries: [HarnessPendingEntry]
  ) -> HarnessStreamEntryMapper.PendingProjection {
    HarnessStreamEntryMapper.mapPending(entries, context: context())
  }

  func human(_ text: String) -> HarnessEntry {
    .delivered(items: [HarnessDeliveredItem(kind: .human, summary: text, shown: text)])
  }

  func tool(
    _ id: String,
    kind: String,
    status: HarnessToolEntryStatus = .completed,
    output: String = "",
    diff: (old: String, new: String)? = nil
  ) -> HarnessToolEntry {
    let content: [HarnessACPToolContent] =
      diff.map { [.diff(path: "Sources/\(id).swift", oldText: $0.old, newText: $0.new)] } ?? []
    return HarnessToolEntry(
      id: id, title: "\(id).swift", kind: kind, status: status, content: content, output: output)
  }

  func connected(resumed: Bool) -> HarnessConnectedEntry {
    HarnessConnectedEntry(
      resumed: resumed, agent: "claude-agent-acp", version: "1.0", role: nil, roleSource: nil,
      systemPromptDelivery: .standard, tools: [], allowedSkills: nil, allowedRoles: nil,
      model: "claude-opus-4-6")
  }

  func agentStarted() -> HarnessEntry {
    .agentStarted(
      HarnessAgentStartedEntry(
        child: "s2", childKind: .codex, role: "worker", roleSource: .user, skill: nil,
        group: nil, model: "gpt-5.4-codex", assigned: true))
  }

  private func structuralBoundaryEntries() -> [(String, HarnessEntry)] {
    [
      ("Agent 起動", agentStarted()),
      ("Agent 再開", .agentResumed(child: "s2", childKind: .codex, group: nil)),
      ("組保留", .groupHeld(group: "g1", waitingFor: .turnEnd)),
      ("組配信", .groupDelivered(group: "g1", children: ["s2"])),
      ("親への質問", .askParentAccepted(question: "質問")),
      ("利用者への質問", .askUserAccepted(question: "q1", questions: [])),
      ("回答受領", .userAnswered(question: "q1", answers: ["案1"])),
      ("ツール拒否", .toolRejected(tool: "Skill", error: "不可", reason: .skillUnavailable)),
      (
        "モデル切替",
        .model(
          HarnessModelEntry(
            result: .switched, requested: "m", current: "m", options: [], error: nil))
      ),
      (
        "承認ポリシー切替",
        .approvalPolicy(
          .init(
            result: .switched, policy: .never, requestedMode: "bypassPermissions",
            appliedMode: "bypassPermissions", error: nil))
      ),
      (
        "親 CLI 切替",
        .parentHandoff(
          .init(
            fromKind: .claude, fromModel: nil, toKind: .codex, toModel: nil, recentTurnCount: 0,
            changedFiles: [], totalChangedFileCount: 0, resumableChildren: [],
            totalResumableChildCount: 0))
      ),
      ("非表示の通常完了", .outcome(.completed(waits: [], reportedTo: nil, held: false))),
      ("失敗", .outcome(.failed(reason: "boom", waits: []))),
      ("中断", .cancelled(cause: .interrupt, waits: [])),
      ("再開接続", .connected(connected(resumed: true))),
      ("休止", .released(exited: true)),
      (
        "未配信",
        .undelivered(items: [HarnessDelivery(kind: .notice, summary: "通知", shown: "詳細", text: "詳細")]
        )
      ),
      ("行き詰まり", .deadlock(waitingChildren: ["s2"])),
      ("回答", .message(text: "途中報告")),
    ]
  }
}
