import Foundation
import XCTest

@testable import Orbe

/// `HarnessStreamEntryMapper` の全 22 確定エントリ＋3 進行中エントリの写像・ノイズ抑止・
/// `applyToolContents` 統合・`.delivered` 子報告 ID 抽出境界を守る。
extension HarnessStreamStateAndMappingTests {
  /// 全 22 種の確定エントリと 3 種の進行中エントリを写像し、初回接続メタ集約・通常完了非表示・
  /// 報告先送り（組保留との区別）・遅延ツール差分統合・待機判定の境界を守る。
  func testEntryMapperCoversAll22CommittedAnd3PendingTypesWithNoiseSuppression() throws {
    let context = makeMapperContext(
      sessions: [
        makeSummary(id: "s1", seq: 1, parentId: nil, state: .working, isConnected: true),
        makeSummary(
          id: "s2", seq: 2, parentId: "s1", role: "worker", state: .done, isConnected: false),
      ],
      inquiries: [
        HarnessInquiry(id: "q-open", sessionId: "s1", kind: .question(questions: []))
      ],
      waits: [.parent]
    )

    let entries = buildAll22SampleEntries()
    let projection = HarnessStreamEntryMapper.mapCommitted(entries, context: context)
    let logs = projection.items.compactMap { item -> HarnessStreamLogItem? in
      if case .log(let log) = item.kind { return log }
      return nil
    }

    assertConnectedAndOutcomeNoiseSuppression(logs: logs)
    assertToolMergeAndOrphanContent(logs: logs)
    assertSystemAndWaitLogs(logs: logs)
    assertPending3Types(context: context)
  }

  /// `.delivered` の子報告系は先頭 `s\d+` 抽出かつ既知セッション照合成功時のみ `開く ›` を露出し、
  /// `.skill` は先頭 `/skill` タグと引数を分離する。
  func testDeliveredChildReportsOnlyExposeOpenActionForValidKnownSessionPrefix() throws {
    // 1. 先頭セッション ID 抽出の厳密境界。
    XCTAssertEqual(HarnessStreamEntryMapper.extractLeadingSessionId(from: "s2（plan）完了"), "s2")
    XCTAssertEqual(HarnessStreamEntryMapper.extractLeadingSessionId(from: "s12 failed"), "s12")
    XCTAssertEqual(HarnessStreamEntryMapper.extractLeadingSessionId(from: "s3"), "s3")
    XCTAssertNil(HarnessStreamEntryMapper.extractLeadingSessionId(from: "s2_extra 完了"))
    XCTAssertNil(HarnessStreamEntryMapper.extractLeadingSessionId(from: "s2a 完了"))
    XCTAssertNil(HarnessStreamEntryMapper.extractLeadingSessionId(from: " s2 完了"))
    XCTAssertNil(HarnessStreamEntryMapper.extractLeadingSessionId(from: "s 完了"))

    // 2. 既知セッション照合時のみ openSessionId が付き、休止・親待ち状態も反映される。
    let context = makeMapperContext(
      sessions: [
        makeSummary(id: "s1", seq: 1, parentId: nil, state: .working, isConnected: true),
        makeSummary(
          id: "s2", seq: 2, parentId: "s1", role: "plan", state: .done, isConnected: false),
        makeSummary(
          id: "s3", seq: 3, parentId: "s1", role: "impl", state: .waitingParent, isConnected: true),
      ])
    let delivered: [HarnessEntry] = [
      .delivered(items: [
        HarnessDeliveredItem(kind: .skill, summary: "/ship", shown: "/ship  境界テストを書く"),
        HarnessDeliveredItem(kind: .skill, summary: "plan", shown: "/plan"),
        HarnessDeliveredItem(kind: .childDone, summary: "s2（plan）完了", shown: "完了報告"),
        HarnessDeliveredItem(kind: .childDone, summary: "s99（unknown）完了", shown: "未知子"),
        HarnessDeliveredItem(kind: .childFailed, summary: "s2（plan）失敗", shown: "error"),
        HarnessDeliveredItem(kind: .childQuestion, summary: "s3（impl）からの質問", shown: "確認"),
        HarnessDeliveredItem(kind: .childQuestion, summary: "s2（plan）からの質問", shown: "解決済"),
        HarnessDeliveredItem(kind: .userAnswer, summary: "案 A", shown: "回答本文"),
        HarnessDeliveredItem(kind: .notice, summary: "中断通知", shown: "detail"),
      ])
    ]
    let items = HarnessStreamEntryMapper.mapCommitted(delivered, context: context).items
    XCTAssertEqual(items.count, 9)

    XCTAssertEqual(items[0].kind, .userTurn(skill: "/ship", text: "境界テストを書く"))
    XCTAssertEqual(items[1].kind, .userTurn(skill: "/plan", text: ""))
    XCTAssertTrue(items[0].isTurnAnchor && items[1].isTurnAnchor)

    let doneKnown = try unwrapLog(items[2])
    XCTAssertEqual(doneKnown.openSessionId, "s2", "既知子への報告のみ開くアクションを持つ")
    XCTAssertEqual(doneKnown.note, .key(.harnessLogNoteSuspended), "切断済み子には休止注記が付く")

    let doneUnknown = try unwrapLog(items[3])
    XCTAssertNil(doneUnknown.openSessionId, "未知セッション ID には開くアクションを露出しない")

    let failedKnown = try unwrapLog(items[4])
    XCTAssertEqual(failedKnown.dot, .failure)
    XCTAssertEqual(failedKnown.openSessionId, "s2")
    XCTAssertEqual(failedKnown.bodyBlocks, [.code("error")])

    let qWaiting = try unwrapLog(items[5])
    XCTAssertEqual(qWaiting.dot, .waiting, "waitingParent 中の子の質問は waiting グリフ")
    XCTAssertEqual(qWaiting.openSessionId, "s3")

    let qDone = try unwrapLog(items[6])
    XCTAssertEqual(qDone.dot, .done, "waitingParent でない子の質問は解消済み done グリフ")

    XCTAssertEqual(try unwrapLog(items[7]).verb, .key(.harnessLogVerbAnswer))
    XCTAssertEqual(try unwrapLog(items[8]).dot, .warning)
  }

  // MARK: - Helpers

  private func buildAll22SampleEntries() -> [HarnessEntry] {
    let baseConnected = HarnessConnectedEntry(
      resumed: false, agent: "claude-agent-acp", version: "1.0", role: nil, roleSource: nil,
      systemPromptDelivery: .standard, tools: ["Skill"], allowedSkills: nil, allowedRoles: nil,
      model: "claude-opus-4-6")
    let resumedConnected = HarnessConnectedEntry(
      resumed: true, agent: "claude-agent-acp", version: "1.0", role: nil, roleSource: nil,
      systemPromptDelivery: .standard, tools: [], allowedSkills: nil, allowedRoles: nil, model: nil)
    return [
      .connected(baseConnected),
      .connected(resumedConnected),
      .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "依頼", shown: "進めて")]),
      .thought(text: "方針を検討"),
      .message(text: "回答本文"),
      .tool(
        HarnessToolEntry(
          id: "t1", title: "Foo.swift", kind: nil, status: .completed, content: [], output: "")),
      .toolContent(
        id: "t1", title: "Foo.swift",
        content: [.diff(path: "Sources/Foo.swift", oldText: "a\n", newText: "b\n")]),
      .toolContent(id: "t-orphan", title: "", content: [.text("orphan output")]),
      .skillAccepted(skill: "ship", args: "引数"),
      .agentStarted(
        HarnessAgentStartedEntry(
          child: "s2", childKind: .codex, role: "worker", roleSource: .user, skill: "plan",
          group: nil, model: "gpt-5.4-codex", assigned: true)),
      .agentResumed(child: "s2", childKind: .codex, group: nil),
      .askParentAccepted(question: "古い質問"),
      .askParentAccepted(question: "最新の親待ち質問"),
      .askUserAccepted(
        question: "q-open",
        questions: [
          HarnessUserQuestion(
            question: "方針は?", header: "設計", options: [], multiSelect: false),
          HarnessUserQuestion(
            question: "範囲は?", header: "範囲", options: [], multiSelect: false),
        ]),
      .userAnswered(question: "q-open", answers: ["案1"]),
      .toolRejected(tool: "Skill", error: "不可", reason: .skillUnavailable),
      .autoApproved(title: "Read Foo.swift"),
      .groupHeld(group: "g1", waitingFor: .turnEnd),
      .groupDelivered(group: "g1", children: ["s2"]),
      .model(
        HarnessModelEntry(
          result: .fallback, requested: "m-req", current: "m-cur", options: [], error: "fallback")),
      .deadlock(waitingChildren: ["s2"]),
      .outcome(.completed(waits: [], reportedTo: nil, held: false)),
      .outcome(.completed(waits: [], reportedTo: nil, held: true)),
      .outcome(.failed(reason: "boom", waits: [.child("s2")])),
      .cancelled(cause: .interrupt, waits: [.parent]),
      .released(exited: true),
      .undelivered(items: []),
      .undelivered(items: [
        HarnessDelivery(kind: .notice, summary: "保留通知", shown: "詳細", text: "詳細")
      ]),
    ]
  }

  private func assertConnectedAndOutcomeNoiseSuppression(logs: [HarnessStreamLogItem]) {
    let connectedLogs = logs.filter { $0.verb == .key(.harnessLogVerbConnected) }
    XCTAssertEqual(connectedLogs.count, 1, "初回 !resumed 接続はメタ集約で非表示、2 回目/再開のみログ化")
    XCTAssertEqual(connectedLogs.first?.note, .key(.harnessLogNoteReconnected))

    let deferredLogs = logs.filter { $0.note == .key(.harnessLogNoteReportDeferred) }
    XCTAssertEqual(deferredLogs.count, 1, "held: true の完了のみ報告先送りログになり held: false は非表示")
    XCTAssertEqual(deferredLogs.first?.dot, .idle)
    XCTAssertEqual(deferredLogs.first?.verb, .key(.harnessLogVerbReport))
    XCTAssertEqual(deferredLogs.first?.main, .key(.harnessLogReportDeferredMain))
  }

  private func assertToolMergeAndOrphanContent(logs: [HarnessStreamLogItem]) {
    let mergedEdit = logs.first { $0.verb == .raw("Edit") }
    XCTAssertNotNil(mergedEdit, "後続 .toolContent の diff が先行 .tool へ統合され Edit になる")
    XCTAssertEqual(mergedEdit?.main, .raw("Sources/Foo.swift"))
    XCTAssertEqual(mergedEdit?.diffStats, HarnessDiffStats(added: 1, removed: 1))

    let orphan = logs.first { $0.main == .raw("t-orphan") }
    XCTAssertEqual(orphan?.verb, .raw("Tool"), "孤立 .toolContent（非 diff・空 title）は Tool + id")
    XCTAssertEqual(orphan?.bodyBlocks, [.code("orphan output")])
  }

  private func assertSystemAndWaitLogs(logs: [HarnessStreamLogItem]) {
    let askParents = logs.filter { $0.verb == .raw("AskParent") }
    XCTAssertEqual(askParents.map(\.dot), [.done, .waiting], "最新の AskParent のみ waiting")

    let askUser = logs.first { $0.verb == .raw("AskUser") }
    XCTAssertEqual(askUser?.dot, .waiting)
    XCTAssertEqual(askUser?.note, .formatCount(.harnessLogNoteQuestionCount, 2))

    XCTAssertEqual(
      logs.first { $0.verb == .raw("Group") && $0.main == .raw("g1") }?.dot, .done,
      "後続に groupDelivered がある groupHeld は完了済み done")
    XCTAssertEqual(
      logs.first { $0.verb == .raw("Model") }?.dot, .warning, "モデルフォールバックは warning")
    XCTAssertEqual(
      logs.first { $0.note == .key(.harnessLogNoteDeadlock) }?.isWarningEmphasis, true)
    XCTAssertEqual(
      logs.first { $0.verb == .raw("Skill") && $0.dot == .failure }?.note,
      .key(.harnessLogRejectSkillUnavailable))
    XCTAssertEqual(
      logs.first { $0.verb == .key(.harnessLogVerbReleased) }?.main,
      .key(.harnessLogReleasedExited))
    XCTAssertEqual(
      logs.filter { $0.verb == .key(.harnessLogVerbUndelivered) }.count, 1,
      "空の undelivered は非表示、非空のみログ化")
  }

  private func assertPending3Types(context: HarnessStreamEntryMapper.Context) {
    let pending = HarnessStreamEntryMapper.mapPending(
      [
        .tool(
          HarnessToolEntry(
            id: "pt1", title: "run", kind: "execute", status: .completed, content: [],
            output: "out")),
        .thought(text: "思考中"),
        .message(text: "出力中"),
      ],
      context: context)
    XCTAssertEqual(pending.count, 3)
    XCTAssertTrue(pending.allSatisfy { $0.displayIndex == nil && $0.turnIndex == nil })
    if case .log(let log) = pending[0].kind {
      XCTAssertEqual(log.dot, .working, "進行中ツールは status に関わらず working")
      XCTAssertEqual(log.verb, .raw("Bash"))
      XCTAssertEqual(log.note, .key(.harnessLogNoteRunning))
    } else {
      XCTFail("進行中ツールがログにならない")
    }
    XCTAssertEqual(pending[1].kind, .thought(text: "思考中"))
    if case .assistantMessage(let blocks) = pending[2].kind {
      XCTAssertEqual(blocks.first?.text.string, "出力中")
    } else {
      XCTFail("進行中メッセージが assistantMessage にならない")
    }
  }

  func makeSummary(
    id: String,
    seq: Int,
    parentId: String?,
    role: String? = nil,
    state: HarnessSessionState = .idle,
    isConnected: Bool = true
  ) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: id, seq: seq, kind: .claude, parentId: parentId, role: role,
      roleSource: role == nil ? nil : .user, model: "claude-opus-4-6", state: state,
      isConnected: isConnected)
  }

  func makeMapperContext(
    sessionId: String = "s1",
    isRoot: Bool = true,
    sessions: [HarnessStreamSessionSummary],
    activeGroups: [HarnessGroupTracker.GroupSnapshot] = [],
    inquiries: [HarnessInquiry] = [],
    waits: [HarnessWait] = []
  ) -> HarnessStreamEntryMapper.Context {
    HarnessStreamEntryMapper.Context(
      sessionId: sessionId,
      isRootSession: isRoot,
      sessionsById: Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) }),
      activeGroups: activeGroups,
      activeInquiries: inquiries,
      sessionWaits: waits,
      markdownBlocks: { PrCommentMarkdown.blocks($0, style: .harnessStream) },
      diffResult: { HarnessDiffBuilder.build(oldText: $0, newText: $1) }
    )
  }

  func unwrapLog(
    _ item: HarnessStreamItem, file: StaticString = #filePath, line: UInt = #line
  ) throws -> HarnessStreamLogItem {
    guard case .log(let log) = item.kind else {
      XCTFail("ログ項目ではない: \(item.kind)", file: file, line: line)
      throw CancellationError()
    }
    return log
  }
}
