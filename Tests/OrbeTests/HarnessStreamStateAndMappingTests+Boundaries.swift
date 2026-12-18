import Foundation
import XCTest

@testable import Orbe

/// ストリーム写像の破棄境界・展開ボディ上限・Bidi/ANSI 無害化・親側 `.childQuestion` 最新限定・
/// 拒否理由／モデルフォールバック／英語単複／`.connecting` 非休止の境界を守る。
extension HarnessStreamStateAndMappingTests {
  /// `.groupHeld` は破棄境界（`.cancelled`・`.outcome(.cancelled)`・非ルート `.outcome(.failed)`）
  /// および旧行・非ライブ時に `.idle` となり、同名組を再生成して完了しても旧世代を配送済み誤判定しない。
  func testGroupHeldDiscardBoundariesAndSameNameRegeneration() throws {
    let sessions = [
      makeSummary(id: "s1", seq: 1, parentId: nil, state: .working),
      makeSummary(id: "s2", seq: 2, parentId: "s1", role: "r1", state: .working),
      makeSummary(id: "s3", seq: 3, parentId: "s1", role: "r2", state: .working),
    ]
    let activeGroup = HarnessGroupTracker.GroupSnapshot(
      parentId: "s1", name: "g", isOpen: false, members: ["s3"], pendingMembers: ["s3"])
    let liveCtx = makeMapperContext(isRoot: true, sessions: sessions, activeGroups: [activeGroup])

    // 1. 同一ライブ組の連続 groupHeld は最新行のみ .working、旧行は .idle。非ライブ時も .idle。
    let consecutive = HarnessStreamEntryMapper.mapCommitted(
      [
        .groupHeld(group: "g", waitingFor: .turnEnd),
        .groupHeld(group: "g", waitingFor: .sessions(["s3"])),
      ],
      context: liveCtx
    ).items
    XCTAssertEqual(try unwrapLog(consecutive[0]).dot, .idle, "旧 groupHeld は同時回転しない")
    XCTAssertEqual(try unwrapLog(consecutive[1]).dot, .working, "最新ライブ groupHeld のみ working")

    let nonLiveCtx = makeMapperContext(isRoot: true, sessions: sessions, activeGroups: [])
    let nonLiveHeld = HarnessStreamEntryMapper.mapCommitted(
      [.groupHeld(group: "g", waitingFor: .sessions(["s3"]))],
      context: nonLiveCtx
    ).items
    XCTAssertEqual(
      try unwrapLog(nonLiveHeld[0]).dot, .idle,
      "activeGroups が空の非ライブ時は単独最新 groupHeld でも .idle になる")

    // 2. .cancelled / .outcome(.cancelled) / 非ルート .outcome(.failed) は破棄境界となる。
    let discardCases: [(isRoot: Bool, boundary: HarnessEntry)] = [
      (true, .cancelled(cause: .interrupt, waits: [])),
      (true, .outcome(.cancelled(cause: .interrupt))),
      (false, .outcome(.failed(reason: "child boom", waits: []))),
    ]
    for (isRoot, boundary) in discardCases {
      let ctx = makeMapperContext(isRoot: isRoot, sessions: sessions, activeGroups: [activeGroup])
      try assertGroupDiscardBoundary(boundary, context: ctx)
    }

    // 3. 単独弁別: 破棄境界なしでの children 非含有旧子、および members 含有＋破棄境界後の旧行。
    try assertIsolatedGroupGenerationGuards(sessions: sessions)

    // 4. 対照: ルート .outcome(.failed) は組を破棄しないため activeGroup の最新行は .working を保つ。
    let rootBeforeFail = HarnessStreamEntryMapper.mapCommitted(
      [
        .groupHeld(group: "g", waitingFor: .sessions(["s3"])),
        .outcome(.failed(reason: "root boom", waits: [])),
      ],
      context: liveCtx
    ).items
    XCTAssertEqual(
      try unwrapLog(rootBeforeFail[0]).dot, .working,
      "ルート親の .outcome(.failed) は組を破棄しない")
  }

  private func assertIsolatedGroupGenerationGuards(
    sessions: [HarnessStreamSessionSummary]
  ) throws {
    let startS2 = HarnessEntry.agentStarted(
      .init(
        child: "s2", childKind: .claude, role: "r1", roleSource: .user, skill: nil,
        group: "g", model: nil, assigned: true))

    // 破棄境界なしで後続 groupDelivered.children に s2 が含まれない場合は配送済み誤判定しない。
    let nonLiveCtx = makeMapperContext(isRoot: true, sessions: sessions, activeGroups: [])
    let otherChildDelivered = HarnessStreamEntryMapper.mapCommitted(
      [startS2, .groupDelivered(group: "g", children: ["s3"])],
      context: nonLiveCtx
    ).items
    XCTAssertEqual(
      try unwrapLog(otherChildDelivered[0]).note,
      .joined(separator: " · ", [.formatString(.harnessLogNoteGroupOnly, "g")]),
      "children に含まれない旧子は破棄境界なしでも配送済みにならない")
    let sameChildDelivered = HarnessStreamEntryMapper.mapCommitted(
      [startS2, .groupDelivered(group: "g", children: ["s2", "s3"])],
      context: nonLiveCtx
    ).items
    XCTAssertEqual(
      try unwrapLog(sameChildDelivered[0]).note,
      .joined(separator: " · ", [.formatString(.harnessLogNoteGroupDelivered, "g")]),
      "対照: children に含まれる子は配送済みになる")

    // activeGroups.members に s2 が含まれていても、破棄境界前の旧行はライブ進捗にならない。
    let s2Active = HarnessGroupTracker.GroupSnapshot(
      parentId: "s1", name: "g", isOpen: false, members: ["s2"], pendingMembers: ["s2"])
    let s2LiveCtx = makeMapperContext(isRoot: true, sessions: sessions, activeGroups: [s2Active])
    let afterDiscard = HarnessStreamEntryMapper.mapCommitted(
      [startS2, .cancelled(cause: .interrupt, waits: [])],
      context: s2LiveCtx
    ).items
    XCTAssertEqual(
      try unwrapLog(afterDiscard[0]).note,
      .joined(separator: " · ", [.formatString(.harnessLogNoteGroupOnly, "g")]),
      "members に含まれていても破棄境界前の参加行はライブ進捗にならない")
    let withoutDiscard = HarnessStreamEntryMapper.mapCommitted([startS2], context: s2LiveCtx).items
    XCTAssertEqual(
      try unwrapLog(withoutDiscard[0]).note,
      .joined(separator: " · ", [.formatGroupProgress(.harnessLogNoteGroupProgress, "g", 0, 1)]),
      "対照: 破棄境界がなければ同一 activeGroup でライブ進捗になる")
  }

  private func assertGroupDiscardBoundary(
    _ boundary: HarnessEntry,
    context ctx: HarnessStreamEntryMapper.Context
  ) throws {
    let entries: [HarnessEntry] = [
      .agentStarted(
        .init(
          child: "s2", childKind: .claude, role: "r1", roleSource: .user, skill: nil,
          group: "g", model: nil, assigned: true)),
      .groupHeld(group: "g", waitingFor: .sessions(["s2"])),
      boundary,
      .agentStarted(
        .init(
          child: "s3", childKind: .claude, role: "r2", roleSource: .user, skill: nil,
          group: "g", model: nil, assigned: true)),
      .groupHeld(group: "g", waitingFor: .sessions(["s3"])),
      .groupDelivered(group: "g", children: ["s3"]),
    ]
    let items = HarnessStreamEntryMapper.mapCommitted(entries, context: ctx).items
    XCTAssertEqual(
      try unwrapLog(items[0]).note,
      .joined(separator: " · ", [.formatString(.harnessLogNoteGroupOnly, "g")]),
      "破棄前の旧世代参加行は同名組の再配送で配送済みにならない")
    XCTAssertEqual(try unwrapLog(items[1]).dot, .idle, "破棄前の groupHeld は idle に留まる")
    XCTAssertEqual(try unwrapLog(items[4]).dot, .done, "再生成後の groupHeld は done になる")

    let preDiscardOnly = HarnessStreamEntryMapper.mapCommitted(
      [.groupHeld(group: "g", waitingFor: .sessions(["s2"])), boundary],
      context: ctx
    ).items
    XCTAssertEqual(
      try unwrapLog(preDiscardOnly[0]).dot, .idle,
      "同名ライブ組があっても破棄境界より前の groupHeld はスピナーを再開しない")
  }

  /// `BodyBuilder` の 16 ブロック／64 KiB／400 行上限と省略通知、および外部由来テキストの
  /// Bidi・ANSI・改行無害化を守る。
  func testBodyBuilderCapsAndExternalTextSanitization() throws {
    let sessions = [
      makeSummary(id: "s1", seq: 1, parentId: nil, state: .working),
      makeSummary(id: "s2", seq: 2, parentId: "s1", role: "worker", state: .working),
    ]
    let ctx = makeMapperContext(sessions: sessions)
    try assertBodyBuilderBlockByteAndLineCaps(context: ctx)
    try assertExternalTextSanitization(context: ctx)
  }

  private func assertBodyBuilderBlockByteAndLineCaps(
    context ctx: HarnessStreamEntryMapper.Context
  ) throws {
    // 1. 16 ブロック上限超過 → 16 ブロック + 省略通知 1 行 = 17 ブロック。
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

    // 2. 64 KiB バイト上限超過・400 行上限超過で省略通知が付く。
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
    // 3. diff.path・Agent.group・connected・model・展開ボディの Bidi / ANSI / CR 無害化。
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
      resumed: true, agent: "acp\u{202E}\n", version: "1\u{202E}", role: nil, roleSource: nil,
      systemPromptDelivery: .standard, tools: [], allowedSkills: nil, allowedRoles: nil,
      model: "mod\u{202E}\n")
    let dirtyEntries: [HarnessEntry] = [
      .connected(dirtyConnected),
      .tool(dirtyTool),
      .agentStarted(
        .init(
          child: "s2", childKind: .claude, role: "r\u{202E}", roleSource: .user, skill: nil,
          group: dirtyGroup, model: nil, assigned: true)),
    ]
    let dirtyItems = HarnessStreamEntryMapper.mapCommitted(dirtyEntries, context: ctx).items
    let connLog = try unwrapLog(dirtyItems[0])
    let toolLog = try XCTUnwrap(try unwrapWorkGroup(dirtyItems[1]).steps.first?.log)
    let agentLog = try unwrapLog(dirtyItems[2])
    let loc = LocalizationStore(language: .ja)
    XCTAssertEqual(connLog.main.resolve(with: loc), "acp 1 / mod")
    XCTAssertEqual(toolLog.main.resolve(with: loc), "edit  src/evil .swift")
    XCTAssertEqual(agentLog.main.resolve(with: loc), "s2  r")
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

  /// 親 `.childQuestion` 最新未回答限定・`.roleSkillUnavailable` 分類・`current == nil` `.fallback`・
  /// 英語単複 5 キー・`.connecting` 非休止統一を守る。
  func testChildQuestionLatestRoleSkillFallbackPluralsAndConnectingNotSuspended() throws {
    let sessions = [
      makeSummary(id: "s1", seq: 1, parentId: nil, state: .working, isConnected: true),
      makeSummary(
        id: "s2", seq: 2, parentId: "s1", role: "w", state: .waitingParent, isConnected: true),
      makeSummary(
        id: "s3", seq: 3, parentId: "s1", role: "c", state: .connecting, isConnected: false),
      makeSummary(id: "s4", seq: 4, parentId: "s1", role: "d", state: .done, isConnected: false),
    ]
    let ctx = makeMapperContext(sessions: sessions)

    // 1. 親 .childQuestion は同一子の最新未回答のみ .waiting、後続 .agentResumed でクリアされる。
    let twoQuestions = HarnessStreamEntryMapper.mapCommitted(
      [
        .delivered(items: [.init(kind: .childQuestion, summary: "s2 質問1", shown: "q1")]),
        .delivered(items: [.init(kind: .childQuestion, summary: "s2 質問2", shown: "q2")]),
      ], context: ctx
    ).items
    XCTAssertEqual(try unwrapLog(twoQuestions[0]).dot, .done, "過去の回答済み childQuestion は done")
    XCTAssertEqual(try unwrapLog(twoQuestions[1]).dot, .waiting, "最新の未回答 childQuestion のみ waiting")

    let resumedClears = HarnessStreamEntryMapper.mapCommitted(
      [
        .delivered(items: [.init(kind: .childQuestion, summary: "s2 質問1", shown: "q1")]),
        .agentResumed(child: "s2", childKind: .claude, group: nil),
      ], context: ctx
    ).items
    XCTAssertEqual(
      try unwrapLog(resumedClears[0]).dot, .done, "後続 .agentResumed がある childQuestion は done")

    // 2. .roleSkillUnavailable はスキル利用不可、.roleUnavailable は役割利用不可、fallback current:nil は矢印なし。
    let miscItems = HarnessStreamEntryMapper.mapCommitted(
      [
        .toolRejected(tool: "Agent", error: "bad skill", reason: .roleSkillUnavailable),
        .toolRejected(tool: "Agent", error: "bad role", reason: .roleUnavailable),
        .model(.init(result: .fallback, requested: "m-req", current: nil, options: [], error: nil)),
        .model(
          .init(result: .fallback, requested: "m-req", current: "m-cur", options: [], error: nil)),
        .delivered(items: [
          .init(kind: .childDone, summary: "s3（c）完了", shown: "ok"),
          .init(kind: .childDone, summary: "s4（d）完了", shown: "ok"),
        ]),
      ], context: ctx
    ).items
    XCTAssertEqual(try unwrapLog(miscItems[0]).note, .key(.harnessLogRejectSkillUnavailable))
    XCTAssertEqual(try unwrapLog(miscItems[1]).note, .key(.harnessLogRejectRoleUnavailable))
    XCTAssertEqual(try unwrapLog(miscItems[2]).main, .raw("m-req"), "current == nil で末尾矢印を残さない")
    XCTAssertEqual(try unwrapLog(miscItems[3]).main, .raw("m-req → m-cur"))

    // 3. .connecting は未接続でも非休止（isSuspended == false）。
    XCTAssertFalse(sessions[2].isSuspended, ".connecting は休止扱いにしない")
    XCTAssertTrue(sessions[3].isSuspended, "未接続の .done は休止扱い")
    XCTAssertNil(try unwrapLog(miscItems[4]).note, ".connecting の子に休止注記を付けない")
    XCTAssertEqual(try unwrapLog(miscItems[5]).note, .key(.harnessLogNoteSuspended))

    // 4. 英語単複 5 キー（count == 1 vs 2）。
    assertEnglishPluralsForAllFiveKeys(context: ctx)
  }

  private func assertEnglishPluralsForAllFiveKeys(context: HarnessStreamEntryMapper.Context) {
    let en = LocalizationStore(language: .en)
    let opt1 = [HarnessACPSelectOption(value: "m1", name: "M1")]
    let opt2 = opt1 + [HarnessACPSelectOption(value: "m2", name: "M2")]
    let items = HarnessStreamEntryMapper.mapCommitted(
      [
        .model(.init(result: .listed, requested: nil, current: "m1", options: opt1, error: nil)),
        .model(.init(result: .listed, requested: nil, current: "m1", options: opt2, error: nil)),
        .outcome(.failed(reason: "e", waits: [.parent])),
        .outcome(.failed(reason: "e", waits: [.parent, .child("s2")])),
        .cancelled(cause: .interrupt, waits: [.parent]),
        .cancelled(cause: .interrupt, waits: [.parent, .child("s2")]),
      ], context: context
    ).items
    XCTAssertEqual((try? unwrapLog(items[0]).note)?.resolve(with: en), "1 item")
    XCTAssertEqual((try? unwrapLog(items[1]).note)?.resolve(with: en), "2 items")
    XCTAssertEqual((try? unwrapLog(items[2]).note)?.resolve(with: en), "1 wait")
    XCTAssertEqual((try? unwrapLog(items[3]).note)?.resolve(with: en), "2 waits")
    XCTAssertEqual((try? unwrapLog(items[4]).note)?.resolve(with: en), "1 remaining wait")
    XCTAssertEqual((try? unwrapLog(items[5]).note)?.resolve(with: en), "2 remaining waits")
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
