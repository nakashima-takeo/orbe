import Foundation
import XCTest

@testable import Orbe

/// `HarnessStreamEntryMapper` の全 23 確定エントリ＋3 進行中エントリの写像・ノイズ抑止・
/// `applyToolContents` 統合・`.delivered` 子報告 ID 抽出境界を守る。
extension HarnessStreamStateAndMappingTests {
  /// 全 23 種の確定エントリと 3 種の進行中エントリを写像し、初回接続メタ集約・通常完了非表示・
  /// 報告先送り（組保留との区別）・遅延ツール差分統合・承認ポリシー 3 結果・待機判定の境界を守る。
  func testEntryMapperCoversAll23CommittedAnd3PendingTypesWithNoiseSuppression() throws {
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

    let entries = buildAll23SampleEntries()
    let projection = HarnessStreamEntryMapper.mapCommitted(entries, context: context)
    XCTAssertEqual(
      projection.items.count, 29,
      "33 入力から初回接続・統合済み toolContent・held:false 通常完了・空 undelivered の 4 件を除いた 29 件")
    let logs = projection.items.compactMap { item -> HarnessStreamLogItem? in
      if case .log(let log) = item.kind { return log }
      return nil
    }
    XCTAssertEqual(logs.count, 26, "非ログ 3 件（userTurn/thought/assistantMessage）＋ログ 26 件")

    assertNonLogItems(items: projection.items)
    assertConnectedAndOutcomeNoiseSuppression(logs: logs)
    assertToolMergeAndOrphanContent(logs: logs)
    assertSystemAndWaitLogs(logs: logs)
    assertApprovalPolicyLogs(logs: logs)
    assertOppositeBranches(context: context)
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
        HarnessDeliveredItem(kind: .skill, summary: "/ship", shown: "  \n /ship  先頭空白付き"),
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
    XCTAssertEqual(items.count, 10)

    XCTAssertEqual(items[0].kind, .userTurn(skill: "/ship", text: "境界テストを書く"))
    XCTAssertEqual(items[1].kind, .userTurn(skill: "/plan", text: ""))
    XCTAssertEqual(
      items[2].kind, .userTurn(skill: "/ship", text: "先頭空白付き"),
      "先頭空白・改行付きスキル入力でも /<skill> タグを二重表示しない")
    XCTAssertTrue(items[0].isTurnAnchor && items[1].isTurnAnchor && items[2].isTurnAnchor)

    let doneKnown = try unwrapLog(items[3])
    XCTAssertEqual(doneKnown.openSessionId, "s2", "既知子への報告のみ開くアクションを持つ")
    XCTAssertEqual(doneKnown.note, .key(.harnessLogNoteSuspended), "切断済み子には休止注記が付く")

    let doneUnknown = try unwrapLog(items[4])
    XCTAssertNil(doneUnknown.openSessionId, "未知セッション ID には開くアクションを露出しない")

    let failedKnown = try unwrapLog(items[5])
    XCTAssertEqual(failedKnown.dot, .failure)
    XCTAssertEqual(failedKnown.openSessionId, "s2")
    XCTAssertEqual(failedKnown.bodyBlocks, [.code("error")])

    let qWaiting = try unwrapLog(items[6])
    XCTAssertEqual(qWaiting.dot, .waiting, "waitingParent 中の子の質問は waiting グリフ")
    XCTAssertEqual(qWaiting.openSessionId, "s3")

    let qDone = try unwrapLog(items[7])
    XCTAssertEqual(qDone.dot, .done, "waitingParent でない子の質問は解消済み done グリフ")

    XCTAssertEqual(try unwrapLog(items[8]).verb, .key(.harnessLogVerbAnswer))
    XCTAssertEqual(try unwrapLog(items[9]).dot, .warning)
  }

  // MARK: - Helpers

  private func buildAll23SampleEntries() -> [HarnessEntry] {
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
      .outcome(.cancelled(cause: .interrupt)),
      .cancelled(cause: .interrupt, waits: [.parent]),
      .released(exited: true),
      .undelivered(items: []),
      .undelivered(items: [
        HarnessDelivery(kind: .notice, summary: "保留通知", shown: "詳細", text: "詳細")
      ]),
    ] + buildApprovalPolicySampleEntries()
  }

  private func buildApprovalPolicySampleEntries() -> [HarnessEntry] {
    func entry(
      _ r: HarnessApprovalPolicyEventResult, _ p: HarnessApprovalPolicy, _ req: String?,
      _ app: String?, _ err: String?
    ) -> HarnessEntry {
      .approvalPolicy(.init(result: r, policy: p, requestedMode: req, appliedMode: app, error: err))
    }
    return [
      entry(.switched, .never, "bypassPermissions", "bypassPermissions", nil),
      entry(.switched, .auto, "auto", "acceptEdits", "親フォールバック詳細"),
      entry(.fallback, .auto, "auto\u{202E}", "accept-edits", "フォールバック理由"),
      entry(.rejected, .ask, "default", nil, "拒否理由"),
    ]
  }

  private func assertNonLogItems(items: [HarnessStreamItem]) {
    XCTAssertTrue(items.contains { $0.kind == .userTurn(skill: nil, text: "進めて") })
    XCTAssertTrue(items.contains { $0.kind == .thought(text: "方針を検討") })
    let assistantText = items.compactMap { item -> String? in
      if case .assistantMessage(let blocks) = item.kind { return blocks.first?.text.string }
      return nil
    }
    XCTAssertEqual(assistantText, ["回答本文"])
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
    let skillAccepted = logs.first { $0.verb == .raw("Skill") && $0.dot == .chevron }
    XCTAssertEqual(skillAccepted?.main, .raw("ship"))
    XCTAssertEqual(skillAccepted?.note, .raw("引数"))
    XCTAssertEqual(logs.filter { $0.verb == .raw("Agent") }.count, 2)

    let askParents = logs.filter { $0.verb == .raw("AskParent") }
    XCTAssertEqual(askParents.map(\.dot), [.done, .waiting], "最新の AskParent のみ waiting")

    let askUser = logs.first { $0.verb == .raw("AskUser") }
    XCTAssertEqual(askUser?.dot, .waiting)
    XCTAssertEqual(askUser?.note, .formatCount(.harnessLogNoteQuestionCount, 2))

    let answered = logs.first { $0.verb == .key(.harnessLogVerbAnswer) }
    XCTAssertEqual(answered?.main, .raw("案1"))
    XCTAssertEqual(answered?.note, .raw("q-open"))

    let autoApproved = logs.first { $0.verb == .key(.harnessLogVerbAutoApproved) }
    XCTAssertEqual(autoApproved?.main, .raw("Read Foo.swift"))
    XCTAssertEqual(autoApproved?.note, .key(.harnessLogNoteAuto))

    XCTAssertEqual(
      logs.first { $0.verb == .raw("Group") && $0.main == .raw("g1") }?.dot, .done,
      "後続に groupDelivered がある groupHeld は完了済み done")
    let groupDelivered = logs.first { $0.note == .key(.harnessLogNoteGroupBatchDelivered) }
    XCTAssertEqual(groupDelivered?.main, .raw("g1 — s2"))
    XCTAssertEqual(
      logs.first { $0.verb == .raw("Model") }?.dot, .warning, "モデルフォールバックは warning")
    XCTAssertEqual(
      logs.first { $0.note == .key(.harnessLogNoteDeadlock) }?.isWarningEmphasis, true)
    XCTAssertEqual(
      logs.first { $0.verb == .raw("Skill") && $0.dot == .failure }?.note,
      .key(.harnessLogRejectSkillUnavailable))
    let failedOutcome = logs.first { $0.verb == .key(.harnessLogVerbFailed) }
    XCTAssertEqual(failedOutcome?.dot, .failure)
    XCTAssertEqual(failedOutcome?.main, .raw("boom"))
    let cancelledLogs = logs.filter { $0.verb == .key(.harnessLogVerbCancelled) }
    XCTAssertEqual(cancelledLogs.count, 2, ".outcome(.cancelled) と .cancelled の双方がログ化される")
    XCTAssertEqual(cancelledLogs[0].note, nil)
    XCTAssertEqual(
      cancelledLogs[1].note,
      .plural(
        count: 1, one: .harnessLogNoteRemainingWaitsOne, other: .harnessLogNoteRemainingWaitsOther))
    XCTAssertEqual(
      logs.first { $0.verb == .key(.harnessLogVerbReleased) }?.main,
      .key(.harnessLogReleasedExited))
    XCTAssertEqual(
      logs.filter { $0.verb == .key(.harnessLogVerbUndelivered) }.count, 1,
      "空の undelivered は非表示、非空のみログ化")
  }

  private func assertApprovalPolicyLogs(logs: [HarnessStreamLogItem]) {
    let policyLogs = logs.filter { $0.verb == .key(.harnessLogVerbApprovalPolicy) }
    XCTAssertEqual(policyLogs.count, 4)
    XCTAssertEqual(policyLogs[0].dot, .done)
    XCTAssertEqual(policyLogs[0].main, .key(HarnessApprovalPolicy.never.labelKey))
    XCTAssertEqual(policyLogs[0].note, .key(.harnessLogNoteModelSwitched))
    XCTAssertEqual(policyLogs[1].dot, .done)
    XCTAssertEqual(
      policyLogs[1].main,
      .joined(separator: " · ", [.key(HarnessApprovalPolicy.auto.labelKey), .raw("acceptEdits")]))
    XCTAssertEqual(policyLogs[2].dot, .warning)
    XCTAssertEqual(
      policyLogs[2].main,
      .joined(
        separator: " · ", [.key(HarnessApprovalPolicy.auto.labelKey), .raw("auto → accept-edits")]))
    XCTAssertEqual(policyLogs[2].note, .key(.harnessLogNoteModelFallback))
    XCTAssertEqual(policyLogs[3].dot, .failure)
    XCTAssertEqual(policyLogs[3].main, .key(HarnessApprovalPolicy.ask.labelKey))
    XCTAssertEqual(policyLogs[3].note, .key(.harnessLogNoteModelRejected))
    XCTAssertEqual(policyLogs[3].bodyBlocks.first, .code("拒否理由"))
  }

  private func assertOppositeBranches(context: HarnessStreamEntryMapper.Context) {
    let conn = HarnessConnectedEntry(
      resumed: false, agent: "acp", version: "1", role: nil, roleSource: nil,
      systemPromptDelivery: .standard, tools: [], allowedSkills: nil, allowedRoles: nil, model: nil)
    let connItems = HarnessStreamEntryMapper.mapCommitted(
      [.connected(conn), .connected(conn)], context: context
    ).items
    XCTAssertEqual(connItems.count, 1, "2 回目の !resumed 接続はログ化される")
    XCTAssertEqual(try? unwrapLog(connItems[0]).note, .key(.harnessLogNoteConnected))

    let toolItems = HarnessStreamEntryMapper.mapCommitted(
      [
        .tool(.init(id: "f", title: "f", kind: nil, status: .failed, content: [], output: "")),
        .tool(.init(id: "u", title: "u", kind: nil, status: .unknown, content: [], output: "")),
        .tool(.init(id: "p", title: "p", kind: nil, status: .inProgress, content: [], output: "")),
      ], context: context
    ).items
    XCTAssertEqual(try? unwrapLog(toolItems[0]).dot, .failure)
    XCTAssertEqual(try? unwrapLog(toolItems[1]).dot, .warning)
    XCTAssertEqual(try? unwrapLog(toolItems[2]).dot, .working)

    let doneQuestion = HarnessStreamEntryMapper.mapCommitted(
      [
        .askUserAccepted(
          question: "q-closed",
          questions: [.init(question: "Q", header: "", options: [], multiSelect: false)])
      ], context: context
    ).items
    XCTAssertEqual(try? unwrapLog(doneQuestion[0]).dot, .done, "非待機質問は done")
    XCTAssertNil(try? unwrapLog(doneQuestion[0]).note, "単一質問は件数注記なし")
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
    isRoot: Bool = true,
    sessions: [HarnessStreamSessionSummary],
    activeGroups: [HarnessGroupTracker.GroupSnapshot] = [],
    inquiries: [HarnessInquiry] = [],
    waits: [HarnessWait] = []
  ) -> HarnessStreamEntryMapper.Context {
    HarnessStreamEntryMapper.Context(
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
