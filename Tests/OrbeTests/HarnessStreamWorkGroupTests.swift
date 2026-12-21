import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 確定済み作業ステップの静的集約（ツール・思考・孤立遅延差分・スキル受付・委譲・子報告・子質問・
/// 回答記録/配信・組保留/配信）、付随記録（自動許可）の吸収範囲、構造イベントと途中待ち完了の分断/透過、
/// 進行中回答のみを合成する `PendingProjection`、ロール併記と ID 一意性を守る。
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
    XCTAssertFalse(group.isThoughtOnly)

    let thoughts = try unwrapWorkGroup(items[4])
    XCTAssertTrue(thoughts.isThoughtOnly)
    XCTAssertEqual(thoughts.steps.map(\.id), ["wg-10-thought-0", "wg-10-thought-1"])
  }

  /// 自動許可は実作業 1 件以上の区間でだけ付随記録として吸収され、ステップ数と内訳に数えない。
  /// 実作業 0 件の区間（モデル切替など構造行の直前）では作業まとめ行にせず 1 行ログとして露出する。
  func testAutoApprovedIsAbsorbedOnlyAlongsidePrimaryWork() throws {
    let items = mapCommitted([
      human("編集してください。"),
      .autoApproved(title: "Edit A.swift"),
      .tool(tool("t1", kind: "edit", diff: ("a\n", "b\n"))),
      .autoApproved(title: "Bash swift build"),
      .tool(tool("t2", kind: "execute", output: "ok")),
      .message(text: "完了"),
      .autoApproved(title: "Standalone tool"),
      .model(
        HarnessModelEntry(
          result: .switched, requested: "m", current: "m", options: [], error: nil)),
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

  /// 進行中ツール・思考は表示列へ混ぜず、進行中回答のみを `p-message-0` として合成する。
  /// 先行する進行中ツールが消えても進行中回答 ID は変わらない。
  func testPendingProjectsOnlyMessagesAndKeepsMessageIdAcrossToolRemoval() {
    let committed = HarnessStreamEntryMapper.mapCommitted([human("依頼")], context: context())
    let onlyTools = HarnessStreamEntryMapper.composeDisplayedItems(
      committed: committed,
      pending: mapPending([
        .thought(text: "思考中"),
        .tool(tool("ta", kind: "read", status: .inProgress)),
      ]))
    XCTAssertEqual(onlyTools.items.map(\.id), ["c-0-0"], "進行中ツール・思考は作業グループへ出さない")
    XCTAssertNil(onlyTools.streamingMessageItemId)

    let before = HarnessStreamEntryMapper.composeDisplayedItems(
      committed: committed,
      pending: mapPending([
        .tool(tool("t-orbe", kind: "other", status: .inProgress)),
        .tool(tool("ta", kind: "read", status: .inProgress)),
        .message(text: "途中"),
      ]))
    let after = HarnessStreamEntryMapper.composeDisplayedItems(
      committed: committed,
      pending: mapPending([
        .tool(tool("ta", kind: "read", status: .inProgress)),
        .message(text: "途中"),
      ]))

    XCTAssertEqual(before.items.map(\.id), ["c-0-0", "p-message-0"])
    XCTAssertEqual(after.items.map(\.id), ["c-0-0", "p-message-0"])
    XCTAssertEqual(after.streamingMessageItemId, "p-message-0")
    XCTAssertEqual(after.items.last?.turnIndex, 0, "進行中回答は確定最終ターンに属する")
  }

  /// 構造イベントとメタなし通常着地完了は作業グループを分断し、初回接続・空の配信/未配信・接続解放・途中待ち完了は分断しない。
  /// 委譲・子報告・質問・回答・組操作は作業サマリへ静的集約される。
  func testStructuralEntriesSplitWhileTransparentAndWorkEntriesMerge() throws {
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
      .delivered(items: []),
      .released(exited: false),
      .released(exited: true),
      .outcome(.completed(waits: [.child("s2")], reportedTo: nil, held: false, meta: nil)),
      .tool(tool("b", kind: "read", output: "y")),
    ])
    XCTAssertEqual(
      transparent.map(\.id), ["wg-1"], "初回接続・空配信・空未配信・接続解放・途中待ち完了は表示せず分断もしない")
    XCTAssertEqual(transparent.workGroups.first?.workStepCount, 2)

    let mergedWork = mapCommitted([
      human("依頼"),
      .tool(tool("a", kind: "edit", diff: ("a\n", "b\n"))),
      agentStarted(child: "s2", role: "plan"),
      .outcome(.completed(waits: [.child("s2")], reportedTo: nil, held: false, meta: nil)),
      .delivered(items: [
        HarnessDeliveredItem(kind: .childDone, summary: "s2（plan）完了", shown: "計画完了")
      ]),
      agentStarted(child: "s3", role: "reviewer"),
      .groupHeld(group: "g1", waitingFor: .turnEnd),
      .groupDelivered(group: "g1", children: ["s3"]),
      .askParentAccepted(question: "親へ質問"),
      .askUserAccepted(question: "q1", questions: []),
      .userAnswered(question: "q1", answers: ["案1"]),
      .delivered(items: [
        HarnessDeliveredItem(kind: .userAnswer, summary: "案1", shown: "案1")
      ]),
    ])
    XCTAssertEqual(mergedWork.map(\.id), ["c-0-0", "wg-1"])
    let group = try unwrapWorkGroup(mergedWork[1])
    XCTAssertEqual(group.workStepCount, 10)
    XCTAssertEqual(group.delegatedRoles, ["plan", "reviewer"], "重複排除・初出順でロール名を併記する")
  }

  /// 子・孫セッションの再開接続（`resumed: true`）は非表示かつ作業グループを分断しない一方、
  /// 親セッションの再開接続と、親・子とも 2 回目以降の非再開接続は構造ログとして露出し作業区間を分断する。
  func testConnectedTransparencyDiffersBetweenChildResumedAndRootOrLaterFresh() throws {
    let resumedBetweenTools: [HarnessEntry] = [
      .connected(connected(resumed: false)),
      .tool(tool("a", kind: "read", output: "x")),
      .connected(connected(resumed: true)),
      .tool(tool("b", kind: "read", output: "y")),
    ]

    // 1. 子・孫の再開接続は透過（ログ非表示・作業グループ非分断）。
    let childResumed = mapCommitted(resumedBetweenTools, isRoot: false)
    XCTAssertEqual(childResumed.map(\.id), ["wg-1"], "子の再開接続はログを出さず前後の作業を 1 グループに保つ")
    XCTAssertTrue(childResumed.standaloneLogs.isEmpty)
    XCTAssertEqual(childResumed.workGroups.first?.workStepCount, 2)

    // 2. 対照: 親の再開接続は構造ログとして露出し作業グループを分断する。
    let rootResumed = mapCommitted(resumedBetweenTools, isRoot: true)
    XCTAssertEqual(rootResumed.map(\.id), ["wg-1", "c-2", "wg-3"], "親の再開接続は構造行として区間を分断する")
    XCTAssertEqual(rootResumed.standaloneLogs.first?.note, .key(.harnessLogNoteReconnected))

    // 3. 対照: 2 回目以降の非再開接続は親・子いずれでも構造ログとして露出し作業グループを分断する。
    let laterFreshEntries: [HarnessEntry] = [
      .connected(connected(resumed: false)),
      .tool(tool("a", kind: "read", output: "x")),
      .connected(connected(resumed: false)),
      .tool(tool("b", kind: "read", output: "y")),
    ]
    for isRoot in [true, false] {
      let laterFresh = mapCommitted(laterFreshEntries, isRoot: isRoot)
      XCTAssertEqual(
        laterFresh.map(\.id), ["wg-1", "c-2", "wg-3"],
        "2 回目の非再開接続は isRoot=\(isRoot) でも構造行として区間を分断する")
      XCTAssertEqual(laterFresh.standaloneLogs.first?.note, .key(.harnessLogNoteConnected))
    }

    // 4. 子で初回が再開接続、2 回目が非再開接続の順でも、初回は透過・2 回目は露出分断する。
    let childResumedThenFresh = mapCommitted(
      [
        .connected(connected(resumed: true)),
        .tool(tool("a", kind: "read", output: "x")),
        .connected(connected(resumed: false)),
        .tool(tool("b", kind: "read", output: "y")),
      ], isRoot: false)
    XCTAssertEqual(
      childResumedThenFresh.map(\.id), ["wg-1", "c-2", "wg-3"],
      "初回が再開接続でも 2 回目の非再開接続は透過にせず分断する")
    XCTAssertEqual(childResumedThenFresh.standaloneLogs.first?.note, .key(.harnessLogNoteConnected))
  }

  /// 単一 `.delivered` バッチ内で作業ステップと構造行（`.childFailed`）が混在して分断しても、
  /// 開始サブインデックス付き ID（`wg-<entry>-<sub>`）によりグループ ID とステップ ID が衝突しない。
  /// 先行ツールと合流した直後のバッチ内分断および `agentResumed` 単独の `delegatedRoles` も検証する。
  func testMixedDeliveredBatchSplitsWithUniqueSubIndexedGroupIds() throws {
    let items = mapCommitted([
      .delivered(items: [
        HarnessDeliveredItem(kind: .childDone, summary: "s2（plan）完了", shown: "ok1"),
        HarnessDeliveredItem(kind: .childFailed, summary: "s3（reviewer）失敗", shown: "err"),
        HarnessDeliveredItem(kind: .childDone, summary: "s2（plan）再完了", shown: "ok2"),
      ])
    ])
    XCTAssertEqual(items.map(\.id), ["wg-0-0", "c-0-1", "wg-0-2"])
    let first = try unwrapWorkGroup(items[0])
    let second = try unwrapWorkGroup(items[2])
    XCTAssertEqual(first.steps.map(\.id), ["wg-0-0-c-0-0"])
    XCTAssertEqual(second.steps.map(\.id), ["wg-0-2-c-0-2"])
    XCTAssertEqual(first.delegatedRoles, ["plan"])
    XCTAssertFalse(
      first.usesSingleStepDirectBody, "openSessionId を持つ単一子報告はステップ行を経由して開く › を出す")
    XCTAssertTrue(first.isExpandable)

    // 先行ツール（wg-0）へ先頭 .childDone が合流しつつ、同一 .delivered 内の後続分断は wg-1-2 になる。
    let withPrecedingTool = mapCommitted([
      .tool(tool("t1", kind: "read", output: "ok")),
      .delivered(items: [
        HarnessDeliveredItem(kind: .childDone, summary: "s2（plan）完了", shown: "ok1"),
        HarnessDeliveredItem(kind: .childFailed, summary: "s3（reviewer）失敗", shown: "err"),
        HarnessDeliveredItem(kind: .childDone, summary: "s3（reviewer）再完了", shown: "ok2"),
      ]),
    ])
    XCTAssertEqual(withPrecedingTool.map(\.id), ["wg-0", "c-1-1", "wg-1-2"])
    let mergedFirst = try unwrapWorkGroup(withPrecedingTool[0])
    XCTAssertEqual(mergedFirst.steps.map(\.id), ["wg-0-tool-t1", "wg-0-c-1-0"])
    XCTAssertEqual(mergedFirst.delegatedRoles, ["plan"])
    let splitSecond = try unwrapWorkGroup(withPrecedingTool[2])
    XCTAssertEqual(splitSecond.steps.map(\.id), ["wg-1-2-c-1-2"])
    XCTAssertEqual(splitSecond.delegatedRoles, ["reviewer"])

    // agentResumed 単独でも役割ありは役割名、役割なし（未知子）は子 ID を delegatedRoles へ収集する。
    let resumedNamed = try unwrapWorkGroup(
      mapCommitted([.agentResumed(child: "s2", childKind: .agy, group: nil)]).first)
    XCTAssertEqual(resumedNamed.delegatedRoles, ["plan"])
    let resumedRoleless = try unwrapWorkGroup(
      mapCommitted([.agentResumed(child: "s9", childKind: .codex, group: nil)]).first)
    XCTAssertEqual(resumedRoleless.delegatedRoles, ["s9"])
  }
}

extension HarnessStreamWorkGroupTests {
  func context(isRoot: Bool = true) -> HarnessStreamEntryMapper.Context {
    HarnessStreamEntryMapper.Context(
      isRootSession: isRoot,
      sessionsById: [
        "s1": HarnessStreamSessionSummary(
          id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
          model: "claude-opus-4-6", state: .working, isConnected: true),
        "s2": HarnessStreamSessionSummary(
          id: "s2", seq: 2, kind: .agy, parentId: "s1", role: "plan", roleSource: .repository,
          model: "gemini-3-pro", state: .done, isConnected: false),
        "s3": HarnessStreamSessionSummary(
          id: "s3", seq: 3, kind: .codex, parentId: "s1", role: "reviewer", roleSource: .user,
          model: "gpt-5.4-codex", state: .done, isConnected: false),
      ],
      activeGroups: [],
      markdownBlocks: { PrCommentMarkdown.blocks($0, style: .harnessStream) },
      diffResult: { HarnessDiffBuilder.build(oldText: $0, newText: $1) }
    )
  }

  func mapCommitted(_ entries: [HarnessEntry], isRoot: Bool = true) -> [HarnessStreamItem] {
    HarnessStreamEntryMapper.mapCommitted(entries, context: context(isRoot: isRoot)).items
  }

  func mapPending(
    _ entries: [HarnessPendingEntry]
  ) -> HarnessStreamEntryMapper.PendingProjection {
    HarnessStreamEntryMapper.mapPending(
      entries, markdownBlocks: { PrCommentMarkdown.blocks($0, style: .harnessStream) })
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

  func agentStarted(
    child: String = "s2",
    role: String? = "plan",
    kind: HarnessAgentKind = .codex,
    model: String? = "gpt-5.4-codex",
    group: String? = nil
  ) -> HarnessEntry {
    .agentStarted(
      HarnessAgentStartedEntry(
        child: child, childKind: kind, role: role, roleSource: .user, skill: nil,
        group: group, model: model, assigned: true))
  }

  private func structuralBoundaryEntries() -> [(String, HarnessEntry)] {
    let switched = HarnessModelEntry(
      result: .switched, requested: "m", current: "m", options: [], error: nil)
    let policy = HarnessApprovalPolicyEntry(
      result: .switched, policy: .never, requestedMode: "bypassPermissions",
      appliedMode: "bypassPermissions", error: nil)
    let handoff = HarnessParentHandoffEntry(
      fromKind: .claude, fromModel: nil, toKind: .codex, toModel: nil, recentTurnCount: 0,
      changedFiles: [], totalChangedFileCount: 0, resumableChildren: [],
      totalResumableChildCount: 0)
    let meta = HarnessTurnMeta(kind: .claude, model: "claude-opus-4-6", durationMs: 1_200)
    let exhausted = HarnessFallbackExhaustedEntry(
      mode: .stopped, detail: .init(earliestRecoveryAtMs: nil, candidates: []))
    let delivery = HarnessDelivery(kind: .notice, summary: "通知", shown: "詳細", text: "詳細")
    return [
      ("ツール拒否", .toolRejected(tool: "Skill", error: "不可", reason: .skillUnavailable)),
      ("モデル切替", .model(switched)),
      ("承認ポリシー切替", .approvalPolicy(policy)),
      ("親 CLI 切替", .parentHandoff(handoff)),
      ("非表示の通常着地完了", .outcome(.completed(waits: [], reportedTo: nil, held: false))),
      ("メタ付き通常着地完了", .outcome(.completed(waits: [], reportedTo: nil, held: false, meta: meta))),
      ("報告先送り完了", .outcome(.completed(waits: [], reportedTo: nil, held: true))),
      ("失敗", .outcome(.failed(reason: "boom", waits: []))),
      ("ターン中断結果", .outcome(.cancelled(cause: .interrupt))),
      ("中断", .cancelled(cause: .interrupt, waits: [])),
      ("全候補枯渇", .fallbackExhausted(exhausted)),
      ("再開接続", .connected(connected(resumed: true))),
      ("子失敗配信", .delivered(items: [.init(kind: .childFailed, summary: "s2 失敗", shown: "boom")])),
      ("注意通知配信", .delivered(items: [.init(kind: .notice, summary: "中断通知", shown: "詳細")])),
      ("未配信", .undelivered(items: [delivery])),
      ("行き詰まり", .deadlock(waitingChildren: ["s2"])),
      ("回答", .message(text: "途中報告")),
    ]
  }
}
