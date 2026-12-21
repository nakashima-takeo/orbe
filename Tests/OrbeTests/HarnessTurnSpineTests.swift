import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 発言ジャンプバーのターン一覧（確定 1 パス収集・表示列との結合・ライブ状態分類）を守る。
///
/// 壊れると何が起きるか。親の切替境界にギャップが出ない、別 CLI へ切り替えた後のターンが旧 CLI 名で表示される、
/// 再接続やモデル切替が反映されない、ハンドオフ中の過去ターンが稼働中の青に化ける、関係のない子の問い合わせで
/// 最新ターンが確認待ちの黄になる、作業ステップ数や diff がプレビューカードとまとめ行で食い違う。
@MainActor
final class HarnessTurnSpineTests: OrbeTestCase {
  /// ターン起点ごとに 1 件の確定メタが作られ、抜粋は無害化・有界化され、スキル名を前置する。
  func testRecordsFollowTurnAnchorsWithSanitizedBoundedExcerpt() throws {
    let projection = map([
      human("1 件目\u{1B}[31m の依頼"),
      .message(text: "回答"),
      .delivered(items: [
        HarnessDeliveredItem(kind: .skill, summary: "/ship 最後まで", shown: "最後まで")
      ]),
      human(String(repeating: "長", count: 400)),
    ])
    XCTAssertEqual(projection.turnRecords.map(\.anchorId), projection.turnAnchorIDs)
    XCTAssertEqual(projection.turnRecords.map(\.turnIndex), [0, 1, 2])
    XCTAssertFalse(projection.turnRecords[0].promptExcerpt.contains("\u{1B}"), "制御文字を除く")
    XCTAssertTrue(projection.turnRecords[1].promptExcerpt.hasPrefix("/ship"), "スキル名を前置する")
    XCTAssertLessThanOrEqual(projection.turnRecords[2].promptExcerpt.count, 201, "200 字へ有界化する")
  }

  /// 親ハンドオフ直後のターンだけが境界付きになり、CLI／モデルは境界・再接続・モデル切替・完了メタで前方へ伝わる。
  func testHandoffBoundaryAndForwardPropagatedCliAndModel() throws {
    let projection = map(
      [
        .connected(connected(resumed: false, model: "claude-opus-4-6")),
        human("t0"),
        completed(kind: .claude, model: "claude-opus-4-6"),
        handoff(from: .claude, to: .codex, toModel: "gpt-5.4-codex"),
        human("t1"),
        .model(
          HarnessModelEntry(
            result: .switched, requested: "gpt-5.5", current: "gpt-5.5", options: [], error: nil)),
        human("t2"),
        handoff(from: .codex, to: .agy, toModel: nil),
        handoff(from: .agy, to: .claude, toModel: "claude-sonnet-4-6"),
        .connected(connected(resumed: true, model: nil)),
        human("t3"),
      ], sessionKind: .agy)
    let records = projection.turnRecords
    XCTAssertEqual(records.map(\.precededByHandoff), [false, true, false, true], "連続ハンドオフも境界 1 つ")
    XCTAssertEqual(
      records.map(\.inferredKind), [.claude, .codex, .codex, .claude], "初期値は最初の境界の切替元")
    XCTAssertEqual(
      records.map(\.inferredModel),
      ["claude-opus-4-6", "gpt-5.4-codex", "gpt-5.5", "claude-sonnet-4-6"],
      "再開接続のモデル無しは直前のモデルを保つ")
    XCTAssertEqual(records[0].terminalState, .completed)
    XCTAssertEqual(records[0].completionMeta?.durationMs, 1_200)
  }

  /// 報告先送り（`held`）の完了も完了として集め、失敗・中断の終了状態を末尾ターンへ付ける。子は親依頼が起点。
  func testTerminalStatesIncludingHeldCompletionInChildSession() throws {
    let entries: [HarnessEntry] = [
      .delivered(items: [HarnessDeliveredItem(kind: .fromParent, summary: "依頼", shown: "依頼 1")]),
      .outcome(
        .completed(
          waits: [], reportedTo: "s1", held: true,
          meta: HarnessTurnMeta(kind: .codex, model: "gpt-5.4-codex\n", durationMs: 900))),
      .delivered(items: [HarnessDeliveredItem(kind: .fromParent, summary: "依頼", shown: "依頼 2")]),
      .outcome(.failed(reason: "boom", waits: [])),
      .delivered(items: [HarnessDeliveredItem(kind: .fromParent, summary: "依頼", shown: "依頼 3")]),
      .cancelled(cause: .interrupt, waits: []),
      .delivered(items: [HarnessDeliveredItem(kind: .fromParent, summary: "依頼", shown: "依頼 4")]),
      .outcome(.completed(waits: [.child("s3")], reportedTo: nil, held: false, meta: nil)),
    ]
    let records = map(entries, isRoot: false, sessionKind: .codex).turnRecords
    XCTAssertEqual(records.map(\.terminalState), [.completed, .failed, .cancelled, .none])
    XCTAssertEqual(records[0].completionMeta?.model, "gpt-5.4-codex", "完了メタのモデルを無害化する")
    XCTAssertEqual(records[3].inferredKind, .codex, "境界が無ければ表示中セッションの CLI を使う")
  }

  /// 子・孫セッションの再開接続はストリーム上で透過（ログ非表示・作業グループ非分断）になっても、
  /// ターンジャンプ用のモデル前方伝播（`inferredModel` 更新および `model == nil` 時の直前モデル維持）を保つ。
  func testChildTransparentResumedConnectedPropagatesInferredModel() throws {
    let entries: [HarnessEntry] = [
      .connected(connected(resumed: false, model: "gpt-5.4")),
      .delivered(items: [HarnessDeliveredItem(kind: .fromParent, summary: "依頼", shown: "依頼 1")]),
      .tool(tool("a", kind: "read")),
      .connected(connected(resumed: true, model: "gpt-5.5")),
      .tool(tool("b", kind: "read")),
      .outcome(.completed(waits: [], reportedTo: "s1", held: false, meta: nil)),
      .delivered(items: [HarnessDeliveredItem(kind: .fromParent, summary: "依頼", shown: "依頼 2")]),
      .outcome(.completed(waits: [], reportedTo: "s1", held: false, meta: nil)),
      .connected(connected(resumed: true, model: nil)),
      .delivered(items: [HarnessDeliveredItem(kind: .fromParent, summary: "依頼", shown: "依頼 3")]),
    ]
    let projection = map(entries, isRoot: false, sessionKind: .codex)

    XCTAssertTrue(projection.items.standaloneLogs.isEmpty, "子の初回非再開・再開接続はいずれもログ行を出さない")
    XCTAssertEqual(projection.items.workGroups.map(\.id), ["wg-2"], "子の再開接続を挟んでも作業グループが分断されない")
    XCTAssertEqual(projection.items.workGroups.first?.workStepCount, 2)
    XCTAssertEqual(
      projection.turnRecords.map(\.inferredModel), ["gpt-5.4", "gpt-5.5", "gpt-5.5"],
      "透過した再開接続でもモデル更新が後続ターンへ伝播し、model == nil の再開では直前モデルを保つ")

    let spineItems = HarnessTurnSpineBuilder.build(
      records: projection.turnRecords,
      displayedItems: projection.items,
      live: .init(
        isLive: false, sessionId: "s2",
        sessions: [
          session("s2", parent: "s1", kind: .codex, model: nil, state: .done)
        ],
        inquiries: [], hasPendingItems: false))
    XCTAssertEqual(
      spineItems.map { $0.modelPair?.plainText },
      ["gpt-5.4 (codex)", "gpt-5.5 (codex)", "gpt-5.5 (codex)"])
  }

  /// 作業まとめ行の統計を合算し、重みは段階値だけで決まり、自然高さは見本の範囲（27〜45pt）に収まる。
  func testBuildAggregatesWorkGroupStatsAndDiscreteWeight() throws {
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [session("s1", state: .idle)],
      entriesBySession: [
        "s1": [
          human("t0"), .message(text: "短い回答"), completed(kind: .claude, model: "m"),
          human("t1"),
          .tool(tool("a", kind: "edit", diff: ("a\n", "b\nc\n"))),
          .tool(tool("b", kind: "execute", status: .failed)),
          .tool(tool("c", kind: "read")), .tool(tool("d", kind: "read")),
          .message(text: "直しました"), completed(kind: .claude, model: "m"),
        ]
      ])
    let items = model.turnSpine.items
    XCTAssertEqual(items.count, 2)
    XCTAssertEqual(items[1].workStepCount, 4)
    XCTAssertEqual(items[1].failedStepCount, 1)
    XCTAssertEqual(items[1].totalDiffStats, HarnessDiffStats(added: 2, removed: 1))
    XCTAssertEqual(items[0].durationMs, 1_200)
    XCTAssertEqual(HarnessTurnSpineLayout.naturalHeight(weight: items[0].weight), 27, "作業なし短回答")
    XCTAssertEqual(HarnessTurnSpineLayout.naturalHeight(weight: items[1].weight), 40, "4 ステップ＋diff")
    XCTAssertEqual(items[0].modelPair?.plainText, "m (claude)")
  }

  /// 作業サマリへ静的集約される委譲・子報告・子質問・質問回答・組操作が発言ジャンプバーの
  /// `workStepCount` へ作業まとめ行と一致して計上され、付随の自動許可を含めないことを守る。
  func testBuildMatchesWorkGroupStepCountForDelegationReportQuestionAndGroup() throws {
    let entries: [HarnessEntry] = [
      human("t0"), .message(text: "完了"), completed(kind: .claude, model: "m"),
      human("t1"),
      .agentStarted(
        .init(
          child: "s2", childKind: .codex, role: "plan", roleSource: .user, skill: nil, group: "g1",
          model: "gpt-5.4", assigned: true)),
      .outcome(.completed(waits: [.child("s2")], reportedTo: nil, held: false, meta: nil)),
      .delivered(items: [
        HarnessDeliveredItem(kind: .childDone, summary: "s2（plan）完了", shown: "計画完了"),
        HarnessDeliveredItem(kind: .childQuestion, summary: "s2（plan）質問", shown: "確認"),
      ]),
      .agentResumed(child: "s2", childKind: .codex, group: "g1"),
      .groupHeld(group: "g1", waitingFor: .turnEnd),
      .groupDelivered(group: "g1", children: ["s2"]),
      .askUserAccepted(question: "q1", questions: []),
      .userAnswered(question: "q1", answers: ["案1"]),
      .delivered(items: [HarnessDeliveredItem(kind: .userAnswer, summary: "案1", shown: "案1")]),
      .autoApproved(title: "Read Foo.swift"),
      .message(text: "完了"),
      completed(kind: .claude, model: "m"),
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [
        session("s1", state: .idle),
        session("s2", parent: "s1", kind: .codex, model: "gpt-5.4", state: .done),
      ],
      entriesBySession: ["s1": entries])
    let group = try XCTUnwrap(model.displayedItems.workGroups.first)
    XCTAssertEqual(group.workStepCount, 9, "自動許可を除いた 9 件の作業ステップが 1 グループへ集約される")
    XCTAssertTrue(model.displayedItems.standaloneLogs.isEmpty, "委譲・報告・質問・組が構造ログへ漏れない")
    XCTAssertEqual(
      model.turnSpine.items[1].workStepCount, group.workStepCount,
      "発言ジャンプバーのステップ数集計が作業まとめ行と 1 対 1 で一致する")
    XCTAssertEqual(
      model.turnSpine.items[1].weight, 2.4, accuracy: 0.001,
      "構造ログへの二重計上が無く 9 作業ステップ＋短回答の重み（2.4）になる")
  }

  /// リストや引用で構造化された Assistant 回答でも内部ブロック数を再帰合算し、単一段落より重みが縮まない。
  func testStructuredListAndQuoteBlocksAggregateRecursiveWeight() {
    let listMarkdown = """
      - 項目 1
      - 項目 2
      - 項目 3
      - 項目 4
      """
    let quoteMarkdown = """
      > 引用 1
      >
      > 引用 2
      >
      > 引用 3
      >
      > 引用 4
      """
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [session("s1", state: .idle)],
      entriesBySession: [
        "s1": [
          human("t0"), .message(text: "1 段落のみ"), completed(kind: .claude, model: "m"),
          human("t1"), .message(text: listMarkdown), completed(kind: .claude, model: "m"),
          human("t2"), .message(text: quoteMarkdown), completed(kind: .claude, model: "m"),
        ]
      ])
    let items = model.turnSpine.items
    XCTAssertEqual(items.count, 3)
    XCTAssertGreaterThan(items[1].weight, items[0].weight, "4 項目リストは 1 コンテナでも重みが大きい")
    XCTAssertGreaterThan(items[2].weight, items[0].weight, "4 段落引用は 1 コンテナでも重みが大きい")
  }

  /// 現在セッションのモデル（実行中の切替を反映した値）は未完了の最終ターンだけに使い、完了済みターンは実際に使ったモデルを保つ。
  func testCurrentSessionModelAppliesOnlyToOpenLastTurn() throws {
    let past: [HarnessEntry] = [
      human("t0"), completed(kind: .claude, model: "claude-opus-4-6"), human("t1"),
    ]
    let switched = [session("s1", model: "claude-sonnet-4-6", state: .working)]
    func modelPairs(_ entries: [HarnessEntry]) -> [String?] {
      HarnessTurnSpineBuilder.build(
        records: map(entries).turnRecords, displayedItems: map(entries).items,
        live: .init(
          isLive: true, sessionId: "s1", sessions: switched, inquiries: [],
          hasPendingItems: false)
      ).map { $0.modelPair?.plainText }
    }
    XCTAssertEqual(modelPairs(past), ["opus-4-6 (claude)", "sonnet-4-6 (claude)"])
    XCTAssertEqual(
      modelPairs(past + [completed(kind: .claude, model: "claude-opus-4-6")]).last,
      "opus-4-6 (claude)", "完了後の切替は完了済みターンへ遡らない")
  }

  /// ライブ最終ターンの状態は確認待ち＞稼働中の順で、配下の問い合わせだけを数え、ハンドオフ中の接続では過去ターンを青にしない。
  func testLiveStatusPriorityScopedInquiriesAndConnectingGuard() throws {
    let sessions = [
      session("s1", state: .working), session("s2", parent: "s1", state: .permission),
      session("s9", parent: nil, state: .waitingUser),
    ]
    let inquiry = { (sid: String) in
      HarnessInquiry(id: "q-\(sid)", sessionId: sid, kind: .question(questions: []))
    }
    let base: [HarnessEntry] = [human("t0"), completed(kind: .claude, model: "m"), human("t1")]
    func status(
      _ sessions: [HarnessStreamSessionSummary], _ inquiries: [HarnessInquiry],
      entries: [HarnessEntry] = base, isLive: Bool = true
    ) -> HarnessTurnSpineItem.Status? {
      HarnessTurnSpineBuilder.build(
        records: map(entries).turnRecords, displayedItems: map(entries).items,
        live: .init(
          isLive: isLive, sessionId: "s1", sessions: sessions, inquiries: inquiries,
          hasPendingItems: false)
      ).last?.status
    }
    XCTAssertEqual(status(sessions, [inquiry("s2")]), .waiting(count: 1), "子孫の問い合わせは確認待ち")
    XCTAssertEqual(status(sessions, [inquiry("s9")]), .running(.running), "無関係な問い合わせは数えない")
    XCTAssertEqual(status(sessions, [inquiry("s9")], isLive: false), .normal, "非ライブは稼働表示しない")
    var waitingParent = sessions
    waitingParent[0] = session("s1", state: .waitingParent)
    XCTAssertEqual(status(waitingParent, []), .running(.waitingParent), "親待ちは稼働系")
    var connecting = sessions
    connecting[0] = session("s1", state: .connecting)
    let settled = base + [completed(kind: .claude, model: "m")]
    XCTAssertEqual(status(connecting, [], entries: settled), .normal, "完了済みターンは接続中でも青にしない")
    XCTAssertEqual(status(connecting, []), .running(.running), "未完了ターンの接続中は稼働中")
    let failed = base + [.outcome(.failed(reason: "x", waits: []))]
    var idle = sessions
    idle[0] = session("s1", state: .idle)
    XCTAssertEqual(status(idle, [], entries: failed), .failed)
    XCTAssertEqual(status(idle, []), .normal, ".idle は稼働表示にしない")
    var done = sessions
    done[0] = session("s1", state: .done)
    XCTAssertEqual(status(done, []), .normal, ".done は稼働表示にしない")
    var recovering = sessions
    recovering[0] = session("s1", state: .waitingRecovery)
    XCTAssertEqual(
      status(recovering, []), .running(.waitingRecovery),
      ".waitingRecovery は稼働系（回復待ち）として表示する")
  }
}

extension HarnessTurnSpineTests {
  func map(
    _ entries: [HarnessEntry], isRoot: Bool = true, sessionKind: HarnessAgentKind? = .claude
  ) -> HarnessStreamEntryMapper.CommittedProjection {
    HarnessStreamEntryMapper.mapCommitted(
      entries,
      context: HarnessStreamEntryMapper.Context(
        isRootSession: isRoot, sessionsById: [:], activeGroups: [],
        markdownBlocks: { HarnessMarkdown.blocks($0) },
        diffResult: { HarnessDiffBuilder.build(oldText: $0, newText: $1) },
        sessionKind: sessionKind))
  }

  func human(_ text: String) -> HarnessEntry {
    .delivered(items: [HarnessDeliveredItem(kind: .human, summary: text, shown: text)])
  }

  func completed(kind: HarnessAgentKind, model: String) -> HarnessEntry {
    .outcome(
      .completed(
        waits: [], reportedTo: nil, held: false,
        meta: HarnessTurnMeta(kind: kind, model: model, durationMs: 1_200)))
  }

  func handoff(from: HarnessAgentKind, to: HarnessAgentKind, toModel: String?) -> HarnessEntry {
    .parentHandoff(
      HarnessParentHandoffEntry(
        fromKind: from, fromModel: nil, toKind: to, toModel: toModel, recentTurnCount: 1,
        changedFiles: [], totalChangedFileCount: 0, resumableChildren: [],
        totalResumableChildCount: 0))
  }

  func connected(resumed: Bool, model: String?) -> HarnessConnectedEntry {
    HarnessConnectedEntry(
      resumed: resumed, agent: "claude-agent-acp", version: "1.0", role: nil, roleSource: nil,
      systemPromptDelivery: .standard, tools: [], model: model)
  }

  func session(
    _ id: String, parent: String? = nil, kind: HarnessAgentKind = .claude,
    model: String? = "claude-opus-4-6", state: HarnessSessionState
  ) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: id, seq: Int(id.dropFirst()) ?? 1, kind: kind, parentId: parent, role: nil,
      roleSource: nil, model: model, state: state)
  }

  func tool(
    _ id: String, kind: String, status: HarnessToolEntryStatus = .completed,
    diff: (String, String)? = nil
  ) -> HarnessToolEntry {
    let content: [HarnessACPToolContent] =
      diff.map { [.diff(path: "\(id).swift", oldText: $0.0, newText: $0.1)] } ?? []
    return HarnessToolEntry(
      id: id, title: "\(id).swift", kind: kind, status: status, content: content, output: "out")
  }
}
