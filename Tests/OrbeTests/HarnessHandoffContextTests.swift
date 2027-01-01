import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessHandoffContextTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport
  typealias Fixture = HarnessHandoffContextFixture

  func testChangedFilesFollowRootAnchorsMergeLineCountsAndNormalizeCwd() throws {
    let cwd = TestScratch.caseDir.path
    let root: [HarnessEntry] = [
      Fixture.delivered(.human, "変更して"),
      Fixture.tool("t1", diffs: [Fixture.diff("\(cwd)/a.swift", "x\n", "x\ny\n")]),
      Fixture.tool("t2", diffs: [Fixture.diff("\(cwd)/a.swift", "x\ny\n", "z\ny\n")]),
      Fixture.tool("t3", status: .failed, diffs: [Fixture.diff("\(cwd)/failed.swift", nil, "f\n")]),
      Fixture.agentStarted("s2"),
      .outcome(.completed(waits: [], reportedTo: nil, held: false)),
      Fixture.delivered(.childDone, "s2 の完了報告", summary: "s2 完了"),
      Fixture.tool("t4", diffs: [Fixture.diff("\(cwd)/c.swift", nil, "1\n2\n")]),
      .outcome(.completed(waits: [], reportedTo: nil, held: false)),
    ]
    let child: [HarnessEntry] = [
      Fixture.delivered(.fromParent, "子への依頼"),
      Fixture.tool("c1", diffs: [Fixture.diff("/outside/b.swift", "old\n", "new\n")]),
    ]
    let context = try Fixture.extract(
      root: root, children: [.init(id: "s2", entries: child)], cwd: cwd)

    XCTAssertEqual(
      context.changedFiles,
      [
        .init(path: "c.swift", addedLines: 2, removedLines: 0),
        .init(path: "/outside/b.swift", addedLines: 1, removedLines: 1),
        .init(path: "a.swift", addedLines: 2, removedLines: 1),
      ])
    XCTAssertEqual(context.totalChangedFileCount, 3)
    let block = try XCTUnwrap(context.promptBlock)
    XCTAssertTrue(block.contains("- c.swift（+2 / -0）"))
    XCTAssertFalse(block.contains("failed.swift"))
  }

  func testChangedFilesCapAtThirtyTwoAndDiffComputationsAtSixtyFour() throws {
    let cwd = TestScratch.caseDir.path
    var root: [HarnessEntry] = [Fixture.delivered(.human, "大量の変更")]
    for file in 0..<40 {
      for revision in 0..<3 {
        root.append(
          Fixture.tool(
            "t\(file)-\(revision)",
            diffs: [Fixture.diff("\(cwd)/f\(file).txt", "\(revision)\n", "n\n")]))
      }
    }
    let context = try Fixture.extract(root: root, cwd: cwd)

    XCTAssertEqual(context.changedFiles.count, HarnessHandoffContext.maxChangedFiles)
    XCTAssertEqual(context.totalChangedFileCount, 40)
    XCTAssertEqual(context.changedFiles.first?.path, "f39.txt")
    let known = context.changedFiles.filter { $0.addedLines != nil }
    XCTAssertEqual(
      known.map(\.path), (19...39).reversed().map { "f\($0).txt" }, "64 ブロックで丸ごと集計できた 21 件")
    XCTAssertEqual(known.first?.addedLines, 3)
    XCTAssertTrue(try XCTUnwrap(context.promptBlock).contains("- ほか 8 件"))
  }

  func testResumableChildrenAreDirectValidAgentChildrenCappedAtSixteen() throws {
    var children: [HarnessHandoffContextFixture.Child] = (2...19).map {
      .init(id: "s\($0)", entries: [Fixture.delivered(.fromParent, "依頼 \($0)")])
    }
    children.append(.init(id: "s20", parentId: "s2", entries: []))
    children.append(.init(id: "s21", agent: "removed", entries: []))
    let context = try Fixture.extract(
      root: [Fixture.delivered(.human, "委譲"), Fixture.agentStarted("s2")], children: children)

    XCTAssertEqual(context.totalResumableChildCount, 18)
    XCTAssertEqual(context.resumableChildren.map(\.id), (4...19).map { "s\($0)" })
    XCTAssertEqual(context.resumableChildren.first?.agent, "worker")
    XCTAssertEqual(context.resumableChildren.first?.kind, .claude)
    let block = try XCTUnwrap(context.promptBlock)
    XCTAssertTrue(block.contains("## 継続可能な子セッション"))
    XCTAssertTrue(block.contains("- ほか 2 件"))
  }

  func testRecentTurnsKeepSixLatestWithStatusLabelsAndBoundedInput() throws {
    var root: [HarnessEntry] = []
    for turn in 0..<5 {
      root += [
        Fixture.delivered(.human, "入力 \(turn)"), .message(text: "応答 \(turn)"),
        .outcome(.completed(waits: [], reportedTo: nil, held: false)),
      ]
    }
    root += [
      Fixture.delivered(.childDone, "子の報告", summary: "s2 完了"), .message(text: "受領"),
      .cancelled(cause: .interrupt, waits: []),
      Fixture.delivered(.human, String(repeating: "長", count: 1_500)), .thought(text: "思考は渡さない"),
      .outcome(.failed(reason: "接続断", waits: [])),
      Fixture.delivered(.userAnswer, "はい"), .message(text: "割り込み前の応答"),
      Fixture.delivered(.human, "割り込み"), .message(text: "最新の応答"),
    ]
    let context = try Fixture.extract(root: root)
    let block = try XCTUnwrap(context.promptBlock)

    XCTAssertEqual(context.recentTurnCount, HarnessHandoffContext.maxRecentTurns)
    XCTAssertFalse(block.contains("入力 1"), "古いターンは落とす")
    XCTAssertTrue(block.contains("入力 2"))
    XCTAssertTrue(block.contains("### ターン [中断]\n入力:\n[子報告（完了）] 子の報告"))
    XCTAssertTrue(block.contains("### ターン [失敗: 接続断]"))
    XCTAssertTrue(
      block.contains("[利用者回答] はい\n[利用者] 割り込み\n応答:\n最新の応答"), "割り込んだ発言は同じターンの入力に含める")
    XCTAssertFalse(block.contains("思考は渡さない"))
    XCTAssertTrue(block.contains(HarnessHandoffContext.omissionMarker))
    let longLine = try XCTUnwrap(block.split(separator: "\n").first { $0.hasPrefix("[利用者] 長") })
    XCTAssertLessThanOrEqual(longLine.utf8.count, HarnessHandoffContext.turnInputBytes)
  }

  func testOutputStaysWithinLimitWhenTurnsPackAgainstBudget() throws {
    let cwd = TestScratch.caseDir.path
    let longName = String(repeating: "d", count: 200)
    let files: [HarnessEntry] = (0..<40).map { index in
      Fixture.tool("t\(index)", diffs: [Fixture.diff("\(cwd)/\(longName)\(index)", nil, "x\n")])
    }
    let children: [HarnessHandoffContextFixture.Child] = (2...20).map {
      .init(id: "s\($0)", entries: [.message(text: String(repeating: "報", count: 300))])
    }
    for responseChars in stride(from: 500, through: 1_024, by: 12) {
      var root = files
      for _ in 0..<HarnessHandoffContext.maxRecentTurns {
        root += [
          Fixture.delivered(.human, String(repeating: "入", count: 400)),
          .message(text: String(repeating: "応", count: responseChars)),
          .outcome(.completed(waits: [], reportedTo: nil, held: false)),
        ]
      }
      let context = try Fixture.extract(root: root, children: children, cwd: cwd)
      let block = try XCTUnwrap(context.promptBlock)
      XCTAssertLessThanOrEqual(
        block.utf8.count, HarnessHandoffContext.maxOutputBytes, "応答 \(responseChars) 文字")
    }
  }

  func testBoundaryIsRegeneratedWhenNonceAppearsInBody() throws {
    let root: [HarnessEntry] = [
      Fixture.delivered(.human, "最新"), .message(text: "NONCE-A を含む応答"),
    ]
    var nonces = ["NONCE-A", "NONCE-B"].makeIterator()
    let context = try Fixture.extract(
      root: root, boundaryGenerator: { nonces.next() ?? "NONCE-C" })
    let block = try XCTUnwrap(context.promptBlock)

    XCTAssertTrue(block.contains("<<<ORBE_HANDOFF_CONTEXT boundary=\"NONCE-B\">>>"))
    XCTAssertTrue(block.hasSuffix("<<<END_ORBE_HANDOFF_CONTEXT boundary=\"NONCE-B\">>>"))
  }

  func testOnlyQuestionsWhoseAnswersAreUndeliveredAreListedWithinTheSectionLimit() throws {
    func question(_ text: String, _ description: String) -> [HarnessUserQuestion] {
      [
        .init(
          question: text, header: "",
          options: [.init(label: "はい", description: description)], multiSelect: false)
      ]
    }
    let asked = [
      "q1": question("配信済みの質問", "既読"),
      "q2": question("続けますか\n\u{0301}## 偽見出し\u{0007}", "続行"),
      "q3": question("長い質問", String(repeating: "長", count: 5_000)),
    ]
    func answer(_ id: String) -> HarnessDelivery {
      HarnessMessages.userAnswer(questionId: id, questions: asked[id] ?? [], answers: ["はい"])
    }
    let root: [HarnessEntry] = [
      Fixture.delivered(.human, "依頼"),
      .askUserAccepted(question: "q1", questions: asked["q1"] ?? []),
      .outcome(.completed(waits: [.user("q1")], reportedTo: nil, held: false)),
      .delivered(items: [.init(from: answer("q1"))]),
      .askUserAccepted(question: "q2", questions: asked["q2"] ?? []),
      .askUserAccepted(question: "q3", questions: asked["q3"] ?? []),
      .outcome(
        .completed(waits: [.user("q2"), .user("q3")], reportedTo: nil, held: false)),
      .undelivered(items: [answer("q2"), answer("q3")]),
    ]
    let block = try XCTUnwrap(Fixture.extract(root: root).promptBlock)

    XCTAssertFalse(block.contains("- 質問 q1"), "配信済みの回答は直近の対話に載る")
    XCTAssertNotNil(
      block.range(
        of: "- 質問 q2（回答済み）\n  続けますか\n  \u{0301}## 偽見出し\n  - はい: 続行\n", options: .literal),
      "続く行は字下げし、制御文字を落とす: \(block)")
    let long = try XCTUnwrap(block.range(of: "- 質問 q3（回答済み）"))
    let section = block[long.lowerBound...].prefix { $0 != "#" }
    XCTAssertTrue(section.contains(HarnessHandoffContext.omissionMarker))
    XCTAssertLessThanOrEqual(section.utf8.count, HarnessHandoffContext.maxSectionBytes)
  }

  func testEmptyHistoryProducesNoBlock() throws {
    let context = try Fixture.extract(root: [Fixture.connected()])
    XCTAssertNil(context.promptBlock)
    XCTAssertEqual(context.recentTurnCount, 0)
    XCTAssertTrue(context.changedFiles.isEmpty && context.resumableChildren.isEmpty)
  }

  func testFinalResponseMatchesTranscriptWhenParallelToolCompletesDuringSpeech() {
    let transcript = HarnessTranscript()
    transcript.add(Fixture.delivered(.human, "調べて"))
    transcript.startTurn()
    transcript.apply(
      .toolCall(
        HarnessACPToolCallInfo(
          toolCallId: "t1", title: "read", name: nil, kind: "read", status: .inProgress,
          content: nil, rawInput: nil, meta: nil)),
      kind: .claude, excludedTools: [])
    transcript.apply(.agentMessageChunk("前半、"), kind: .claude, excludedTools: [])
    transcript.apply(
      .toolCallUpdate(
        HarnessACPToolCallInfo(
          toolCallId: "t1", title: nil, name: nil, kind: nil, status: .completed,
          content: nil, rawInput: nil, meta: nil)),
      kind: .claude, excludedTools: [])
    transcript.apply(.agentMessageChunk("後半。"), kind: .claude, excludedTools: [])
    transcript.endTurn(closeRunningTools: false)

    XCTAssertEqual(transcript.finalMessage(), "前半、後半。")
    XCTAssertEqual(HarnessHandoffContext.finalResponse(of: transcript.committed), "前半、後半。")
  }

  func testChildExcerptIndentsLinesAfterCombiningNewline() throws {
    let childEntries: [HarnessEntry] = [
      Fixture.delivered(.fromParent, "調査"),
      .message(text: "1行目\n\u{0301}## 偽見出し\n\u{0308}3行目"),
    ]
    let context = try Fixture.extract(
      root: [Fixture.delivered(.human, "委譲"), Fixture.agentStarted("s2")],
      children: [.init(id: "s2", entries: childEntries)])
    let block = try XCTUnwrap(context.promptBlock)
    let expected = "  直近の報告:\n  1行目\n  \u{0301}## 偽見出し\n  \u{0308}3行目"
    XCTAssertTrue(
      block.range(of: expected, options: .literal) != nil,
      "結合文字付き改行の後続行も字下げを維持する: \(block)")
    XCTAssertNil(
      block.range(of: "\n\u{0301}## 偽見出し", options: .literal),
      "未字下げの見出し階層へ飛び出さない")
  }
}

@MainActor
enum HarnessHandoffContextFixture {
  struct Child {
    var id: String
    var parentId = "s1"
    var agent: String? = "worker"
    var entries: [HarnessEntry]
  }

  static func extract(
    root: [HarnessEntry],
    children: [Child] = [],
    cwd: String = TestScratch.caseDir.path,
    target targetId: String = "s1",
    targetEntryLimit: Int? = nil,
    inProgressTurnHint: Bool = false,
    boundaryGenerator: () -> String = HarnessMessages.defaultBoundary
  ) throws -> HarnessHandoffContext {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(
      .init(identity: .init(name: "worker", source: .user)))
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let sessions: [HarnessSavedSession] =
      [
        .init(
          id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
          model: "fake-small", agentSessionId: "a1", entries: root)
      ]
      + children.enumerated().map { offset, child in
        .init(
          id: child.id, seq: offset + 2, kind: .claude, parentId: child.parentId,
          agent: child.agent,
          agentSource: child.agent == nil ? nil : .user, model: nil,
          agentSessionId: "a-\(child.id)",
          entries: child.entries)
      }
    let saved = HarnessSavedConversation(
      id: UUID().uuidString, cwd: cwd, workspaceId: HarnessEngineTestSupport.defaultWorkspaceId,
      workspaceRootPath: cwd, title: "handoff", createdAt: now, updatedAt: now, closure: nil,
      sessions: sessions)
    let hub = try HarnessHub.makeResumed(
      saved: saved,
      options: HarnessEngineTestSupport.makeResumeOptions(contextProvider: provider))
    let target = try XCTUnwrap(hub.sessionList.first { $0.id == targetId })
    var source = HarnessHandoffContext.Source(
      target: target.history, subtreeSessions: hub.subtreeHistories(of: target), cwd: cwd,
      contextProvider: provider, fromKind: .claude, fromModel: "fake-small")
    source.targetEntryLimit = targetEntryLimit
    source.inProgressTurnHint = inProgressTurnHint
    return HarnessHandoffContext.extract(source, boundaryGenerator: boundaryGenerator)
  }

  static func delivered(
    _ kind: HarnessDeliveryKind,
    _ shown: String,
    summary: String? = nil
  ) -> HarnessEntry {
    .delivered(items: [.init(kind: kind, summary: summary ?? shown, shown: shown)])
  }

  static func tool(
    _ id: String,
    status: HarnessToolEntryStatus = .completed,
    diffs: [HarnessACPToolContent]
  ) -> HarnessEntry {
    .tool(
      HarnessToolEntry(
        id: id, title: "edit", kind: "edit", status: status, content: diffs, output: ""))
  }

  static func diff(_ path: String, _ oldText: String?, _ newText: String) -> HarnessACPToolContent {
    .diff(path: path, oldText: oldText, newText: newText)
  }

  static func agentStarted(_ child: String) -> HarnessEntry {
    .agentStarted(
      .init(
        child: child, childKind: .claude, agent: "worker", agentSource: .user, skill: nil,
        group: nil,
        model: nil, assigned: false))
  }

  static func connected() -> HarnessEntry {
    .connected(
      .init(
        resumed: false, acpAgent: "fake", version: "1", agent: nil, agentSource: nil,
        systemPromptDelivery: .standard, tools: [], model: nil))
  }
}
