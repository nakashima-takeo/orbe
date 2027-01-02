import Foundation
import XCTest

@testable import Orbe

extension HarnessStreamStateAndMappingTests {
  func testGroupHeldDiscardBoundariesAndSameNameRegeneration() throws {
    let sessions = [
      makeSummary(id: "s1", seq: 1, parentId: nil, state: .working),
      makeSummary(id: "s2", seq: 2, parentId: "s1", agent: "r1", state: .working),
      makeSummary(id: "s3", seq: 3, parentId: "s1", agent: "r2", state: .working),
    ]
    let activeGroup = HarnessGroupTracker.GroupSnapshot(
      parentId: "s1", name: "g", isOpen: false, members: ["s3"], pendingMembers: ["s3"])
    let liveCtx = makeMapperContext(isRoot: true, sessions: sessions, activeGroups: [activeGroup])

    let consecutive = HarnessStreamEntryMapper.mapCommitted(
      [
        .groupHeld(group: "g", waitingFor: .turnEnd),
        .groupHeld(group: "g", waitingFor: .sessions(["s3"])),
      ],
      context: liveCtx
    ).items.flattenedLogs
    XCTAssertEqual(consecutive[0].dot, .chevron, "groupHeld は確定ログとして静かな chevron を使う")
    XCTAssertEqual(consecutive[1].dot, .chevron, "最新ライブ groupHeld でも作業グループ内にスピナーを出さない")

    let nonLiveCtx = makeMapperContext(isRoot: true, sessions: sessions, activeGroups: [])
    let nonLiveHeld = HarnessStreamEntryMapper.mapCommitted(
      [.groupHeld(group: "g", waitingFor: .sessions(["s3"]))],
      context: nonLiveCtx
    ).items.flattenedLogs
    XCTAssertEqual(nonLiveHeld[0].dot, .chevron)

    let discardCases: [(isRoot: Bool, boundary: HarnessEntry)] = [
      (true, .cancelled(cause: .interrupt, waits: [])),
      (true, .outcome(.cancelled(cause: .interrupt))),
      (false, .outcome(.failed(reason: "child boom", waits: []))),
    ]
    for (isRoot, boundary) in discardCases {
      try assertGroupDiscardBoundary(boundary, isRoot: isRoot, sessions: sessions)
    }

    try assertIsolatedGroupGenerationGuards(sessions: sessions)

    for stopped: HarnessTurnOutcome in [
      .failed(reason: "root boom", waits: []),
      .cancelled(cause: .modelSwitchFailed, waits: [.child("s3")]),
    ] {
      assertGroupOutlives(stopped, liveContext: liveCtx, nonLiveContext: nonLiveCtx)
    }
  }

  private func assertGroupOutlives(
    _ stopped: HarnessTurnOutcome, liveContext: HarnessStreamEntryMapper.Context,
    nonLiveContext: HarnessStreamEntryMapper.Context
  ) {
    let startS3 = HarnessEntry.agentStarted(
      .init(
        child: "s3", childKind: .claude, agent: "r2", agentSource: .user, skill: nil,
        group: "g", model: nil, assigned: true))
    let rootBeforeFail = HarnessStreamEntryMapper.mapCommitted(
      [startS3, .outcome(stopped)],
      context: liveContext
    ).items.flattenedLogs
    XCTAssertEqual(
      rootBeforeFail[0].note,
      .joined(separator: " · ", [.formatGroupProgress(.harnessLogNoteGroupProgress, "g", 0, 1)]),
      "\(stopped): 組を破棄しない（ライブ進捗）")
    let rootBeforeFailDelivered = HarnessStreamEntryMapper.mapCommitted(
      [
        startS3,
        .outcome(stopped),
        .groupDelivered(group: "g", children: ["s3"]),
      ],
      context: nonLiveContext
    ).items.flattenedLogs
    XCTAssertEqual(
      rootBeforeFailDelivered[0].note,
      .joined(separator: " · ", [.formatString(.harnessLogNoteGroupDelivered, "g")]),
      "\(stopped): 組を破棄しない（後続配送）")
  }

  private func assertIsolatedGroupGenerationGuards(
    sessions: [HarnessStreamSessionSummary]
  ) throws {
    let startS2 = HarnessEntry.agentStarted(
      .init(
        child: "s2", childKind: .claude, agent: "r1", agentSource: .user, skill: nil,
        group: "g", model: nil, assigned: true))

    let nonLiveCtx = makeMapperContext(isRoot: true, sessions: sessions, activeGroups: [])
    let otherChildDelivered = HarnessStreamEntryMapper.mapCommitted(
      [startS2, .groupDelivered(group: "g", children: ["s3"])],
      context: nonLiveCtx
    ).items.flattenedLogs
    XCTAssertEqual(
      otherChildDelivered[0].note,
      .joined(separator: " · ", [.formatString(.harnessLogNoteGroupOnly, "g")]),
      "children に含まれない旧子は破棄境界なしでも配送済みにならない")
    let sameChildDelivered = HarnessStreamEntryMapper.mapCommitted(
      [startS2, .groupDelivered(group: "g", children: ["s2", "s3"])],
      context: nonLiveCtx
    ).items.flattenedLogs
    XCTAssertEqual(
      sameChildDelivered[0].note,
      .joined(separator: " · ", [.formatString(.harnessLogNoteGroupDelivered, "g")]),
      "対照: children に含まれる子は配送済みになる")

    let s2Active = HarnessGroupTracker.GroupSnapshot(
      parentId: "s1", name: "g", isOpen: false, members: ["s2"], pendingMembers: ["s2"])
    let s2LiveCtx = makeMapperContext(isRoot: true, sessions: sessions, activeGroups: [s2Active])
    let withoutDiscard = HarnessStreamEntryMapper.mapCommitted([startS2], context: s2LiveCtx)
      .items.flattenedLogs
    XCTAssertEqual(
      withoutDiscard[0].note,
      .joined(separator: " · ", [.formatGroupProgress(.harnessLogNoteGroupProgress, "g", 0, 1)]),
      "対照: 破棄境界がなければ同一 activeGroup でライブ進捗になる")
  }

  private func assertGroupDiscardBoundary(
    _ boundary: HarnessEntry,
    isRoot: Bool,
    sessions: [HarnessStreamSessionSummary]
  ) throws {
    let startS2 = HarnessEntry.agentStarted(
      .init(
        child: "s2", childKind: .claude, agent: "r1", agentSource: .user, skill: nil,
        group: "g", model: nil, assigned: true))
    let groupOnly = HarnessDisplayText.joined(
      separator: " · ", [.formatString(.harnessLogNoteGroupOnly, "g")])
    let groupDeliveredResumed = HarnessDisplayText.joined(
      separator: " · ",
      [.formatString(.harnessLogNoteGroupDelivered, "g"), .key(.harnessLogNoteResumed)])

    let nonLiveCtx = makeMapperContext(isRoot: isRoot, sessions: sessions, activeGroups: [])
    let deliveryEntries: [HarnessEntry] = [
      startS2,
      boundary,
      .agentResumed(child: "s2", childKind: .claude, group: "g"),
      .groupDelivered(group: "g", children: ["s2"]),
    ]
    let s2DeliveryLogs = HarnessStreamEntryMapper.mapCommitted(
      deliveryEntries, context: nonLiveCtx
    ).items.flattenedLogs.filter { $0.openSessionId == "s2" }
    XCTAssertEqual(s2DeliveryLogs.count, 2)
    XCTAssertEqual(
      s2DeliveryLogs[0].note, groupOnly,
      "破棄前の旧世代参加行は同一子の同名組再配送でも配送済みにならない")
    XCTAssertEqual(
      s2DeliveryLogs[1].note, groupDeliveredResumed,
      "対照: 破棄後の新世代参加行は同一子の後続配送で配送済みになる")

    let s2Active = HarnessGroupTracker.GroupSnapshot(
      parentId: "s1", name: "g", isOpen: false, members: ["s2"], pendingMembers: ["s2"])
    let liveCtx = makeMapperContext(isRoot: isRoot, sessions: sessions, activeGroups: [s2Active])
    let activeLogs = HarnessStreamEntryMapper.mapCommitted([startS2, boundary], context: liveCtx)
      .items.flattenedLogs
    XCTAssertEqual(
      activeLogs[0].note, groupOnly,
      "members に含まれる同一子でも破棄境界前の参加行はライブ進捗にならない")
  }

  func testBodyBuilderCapsAndExternalTextSanitization() throws {
    let sessions = [
      makeSummary(id: "s1", seq: 1, parentId: nil, state: .working),
      makeSummary(id: "s2", seq: 2, parentId: "s1", agent: "worker", state: .working),
    ]
    let ctx = makeMapperContext(sessions: sessions)
    try assertBodyBuilderBlockByteAndLineCaps(context: ctx)
    try assertExternalTextSanitization(context: ctx)
  }

  private func assertBodyBuilderBlockByteAndLineCaps(
    context ctx: HarnessStreamEntryMapper.Context
  ) throws {
    let manyContents = (1...18).map { HarnessACPToolContent.text("blk-\($0)") }
    let cappedBlocks = HarnessStreamEntryMapper.mapCommitted(
      [
        .tool(
          .init(
            id: "t1", title: "many", kind: nil, status: .completed, content: manyContents,
            output: ""))
      ],
      context: ctx
    ).items
    let manyLog = try XCTUnwrap(cappedBlocks.flattenedLogs.first, "単発ツールは 1 ステップの作業グループへ畳まれる")
    XCTAssertEqual(manyLog.bodyBlocks.count, HarnessStreamEntryMapper.maxBodyBlocks + 1)
    XCTAssertEqual(manyLog.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))

    let hugeBytes = String(repeating: "a", count: HarnessStreamEntryMapper.maxBodyTextBytes + 1_024)
    let bytesLog = try XCTUnwrap(
      HarnessStreamEntryMapper.mapCommitted(
        [
          .tool(
            .init(
              id: "t2", title: "bytes", kind: nil, status: .completed, content: [.text(hugeBytes)],
              output: ""))
        ],
        context: ctx
      ).items.flattenedLogs.first)
    XCTAssertEqual(bytesLog.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))
    if case .code(let byteText) = bytesLog.bodyBlocks.first {
      XCTAssertEqual(
        byteText.utf8.count, HarnessStreamEntryMapper.maxBodyTextBytes,
        "先頭コードブロックが 64 KiB バイト上限内に切り詰められる")
    } else {
      XCTFail("bytesLog の先頭は code ブロックが期待される")
    }

    let manyLines = (1...420).map { "line-\($0)" }.joined(separator: "\n")
    let linesLog = try XCTUnwrap(
      HarnessStreamEntryMapper.mapCommitted(
        [
          .tool(
            .init(
              id: "t3", title: "lines", kind: nil, status: .completed, content: [.text(manyLines)],
              output: ""))
        ],
        context: ctx
      ).items.flattenedLogs.first)
    XCTAssertEqual(linesLog.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))
    if case .code(let codeText) = linesLog.bodyBlocks.first {
      XCTAssertLessThanOrEqual(
        codeText.split(separator: "\n", omittingEmptySubsequences: false).count,
        HarnessStreamEntryMapper.maxBodyTextLines)
    } else {
      XCTFail("code ブロックが期待される")
    }
  }

  private func assertExternalTextSanitization(context ctx: HarnessStreamEntryMapper.Context) throws
  {
    let dirtyPath = "src/\u{202E}evil\n.swift"
    let dirtyGroup = "grp\u{202E}\n\u{001B}[31mred\u{001B}[0m"
    let dirtyTool = HarnessToolEntry(
      id: "td", title: "edit", kind: "edit", status: .completed,
      content: [
        .diff(path: dirtyPath, oldText: "a\n", newText: "b\n"),
        .text("\u{001B}[31m\u{202E}out\r\nline2\u{001B}[0m"),
      ],
      output: "")
    let dirtyConnected = HarnessConnectedEntry(
      resumed: true, acpAgent: "acp\u{202E}\n", version: "1\u{202E}", agent: nil, agentSource: nil,
      systemPromptDelivery: .standard, tools: [], model: "mod\u{202E}\n")
    let dirtyEntries: [HarnessEntry] = [
      .connected(dirtyConnected),
      .tool(dirtyTool),
      .agentStarted(
        .init(
          child: "s2", childKind: .claude, agent: "r\u{202E}", agentSource: .user, skill: nil,
          group: dirtyGroup, model: nil, assigned: true)),
    ]
    let dirtyItems = HarnessStreamEntryMapper.mapCommitted(dirtyEntries, context: ctx).items
    let connLog = try unwrapLog(dirtyItems[0])
    let group = try unwrapWorkGroup(dirtyItems[1])
    XCTAssertEqual(dirtyItems.count, 2, ".connected は境界ログ、.tool・.agentStarted は 1 つの作業グループへ集約される")
    XCTAssertEqual(group.steps.count, 2)
    let toolLog = group.steps[0].log
    let agentLog = group.steps[1].log
    let loc = LocalizationStore(language: .ja)
    XCTAssertEqual(connLog.main.resolve(with: loc), "acp 1 / mod")
    XCTAssertEqual(toolLog.main.resolve(with: loc), "edit  src/evil .swift")
    XCTAssertEqual(agentLog.main.resolve(with: loc), "r")
    XCTAssertEqual(agentLog.modelPair?.plainText, "opus-4-6 (claude)")
    XCTAssertEqual(
      agentLog.note,
      .joined(separator: " · ", [.formatString(.harnessLogNoteGroupOnly, "grp red")]),
      "グループ名から ANSI パラメータ（[31m / [0m）・Bidi・改行を完全に除去する")
    if case .code(let sanitizedOut) = toolLog.bodyBlocks[1] {
      XCTAssertEqual(
        sanitizedOut, "out\nline2",
        "展開ボディから ANSI パラメータ・Bidi・CR を完全に除去し本文のみ残す")
    } else {
      XCTFail("無害化済みテキストブロックが期待される")
    }
  }

  func testSkillUnavailableFallbackAndEnglishPlurals() throws {
    let ctx = makeMapperContext(sessions: [
      makeSummary(id: "s1", seq: 1, parentId: nil, state: .working)
    ])

    let miscLogs = HarnessStreamEntryMapper.mapCommitted(
      [
        .toolRejected(tool: "Agent", error: "bad skill", reason: .skillUnavailable),
        .toolRejected(tool: "Agent", error: "bad agent", reason: .agentUnavailable),
        .model(.init(result: .fallback, requested: "m-req", current: nil, options: [], error: nil)),
        .model(
          .init(result: .fallback, requested: "m-req", current: "m-cur", options: [], error: nil)),
      ], context: ctx
    ).items.flattenedLogs
    XCTAssertEqual(miscLogs[0].note, .key(.harnessLogRejectSkillUnavailable))
    XCTAssertEqual(miscLogs[1].note, .key(.harnessLogRejectAgentUnavailable))
    XCTAssertEqual(miscLogs[2].main, .raw("m-req"), "current == nil で末尾矢印を残さない")
    XCTAssertEqual(miscLogs[3].main, .raw("m-req → m-cur"))

    assertEnglishPluralsForAllFiveKeys(context: ctx)
  }

  private func assertEnglishPluralsForAllFiveKeys(context: HarnessStreamEntryMapper.Context) {
    let en = LocalizationStore(language: .en)
    let opt1 = [HarnessACPSelectOption(value: "m1", name: "M1")]
    let opt2 = opt1 + [HarnessACPSelectOption(value: "m2", name: "M2")]
    let logs = HarnessStreamEntryMapper.mapCommitted(
      [
        .model(.init(result: .listed, requested: nil, current: "m1", options: opt1, error: nil)),
        .model(.init(result: .listed, requested: nil, current: "m1", options: opt2, error: nil)),
        .outcome(.failed(reason: "e", waits: [.parent])),
        .outcome(.failed(reason: "e", waits: [.parent, .child("s2")])),
        .cancelled(cause: .interrupt, waits: [.parent]),
        .cancelled(cause: .interrupt, waits: [.parent, .child("s2")]),
      ], context: context
    ).items.flattenedLogs
    XCTAssertEqual(logs[0].note?.resolve(with: en), "1 item")
    XCTAssertEqual(logs[1].note?.resolve(with: en), "2 items")
    XCTAssertEqual(logs[2].note?.resolve(with: en), "1 wait")
    XCTAssertEqual(logs[3].note?.resolve(with: en), "2 waits")
    XCTAssertEqual(logs[4].note?.resolve(with: en), "1 remaining wait")
    XCTAssertEqual(logs[5].note?.resolve(with: en), "2 remaining waits")
    XCTAssertEqual(
      en.plural(1, one: .harnessDiffHunkSkippedOne, other: .harnessDiffHunkSkippedOther),
      "⋯ 1 line hidden")
    XCTAssertEqual(
      en.plural(2, one: .harnessDiffHunkSkippedOne, other: .harnessDiffHunkSkippedOther),
      "⋯ 2 lines hidden")
    XCTAssertEqual(
      en.plural(1, one: .harnessDiffTruncatedNoticeOne, other: .harnessDiffTruncatedNoticeOther),
      "1 more line omitted. Press ⌘E to view the full diff.")
    XCTAssertEqual(
      en.plural(2, one: .harnessDiffTruncatedNoticeOne, other: .harnessDiffTruncatedNoticeOther),
      "2 more lines omitted. Press ⌘E to view the full diff.")
  }
}
