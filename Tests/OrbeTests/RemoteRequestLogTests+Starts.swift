import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension RemoteRequestLogTests {
  private typealias Progress = RemoteRequestLog.Progress<StartConversationReply>

  private static let tabId = 7

  private var promptsFolder: URL {
    TestScratch.caseDir.appendingPathComponent(RemoteStartPrompts.folderName)
  }

  private func promptFiles() -> Set<String> {
    Set((try? FileManager.default.contentsOfDirectory(atPath: promptsFolder.path)) ?? [])
  }

  private func request(
    _ prompt: String = "直して", source: String? = nil
  ) -> StartConversationRequest {
    StartConversationRequest(
      workspaceId: FakeControlTarget.workspaceId, agent: "claude", prompt: prompt,
      requestId: UUID(), source: source)
  }

  private func run(
    _ request: StartConversationRequest, in log: RemoteRequestLog,
    finish: @escaping @MainActor (Progress) async -> StartConversationReply
  ) async -> Result<StartConversationReply, ControlError> {
    await log.run(
      key(1, request.requestId), verb: RemoteRequestLog.startVerb,
      ifInterrupted: StartConversationReply(outcome: .unknown), conversation: request
    ) { () throws(ControlError) in
      self.starts += 1
      return RemoteRequestLog.Started(
        ifInterrupted: StartConversationReply(outcome: .unknown), finish: finish)
    }
  }

  @discardableResult
  private func start(
    _ request: StartConversationRequest, in log: RemoteRequestLog,
    as outcome: StartConversationReply.Outcome = .failed, _ message: String? = nil,
    stateChangedAt: RemoteTimestamp? = nil
  ) throws -> StartConversationReply {
    try Support.awaitMain {
      try await self.run(request, in: log) { _ in
        StartConversationReply(outcome: outcome, message: message, stateChangedAt: stateChangedAt)
      }.get()
    }
  }

  private func listed(by log: RemoteRequestLog) -> RemoteState {
    log.addStarts(
      to: RemoteState(
        workspaces: [],
        tabs: [
          RemoteState.Tab(
            tabId: Self.tabId, workspaceId: FakeControlTarget.workspaceId, order: 0, title: "",
            kind: "terminal", agent: nil, agentState: nil, stateChangedAt: nil, message: nil,
            dormant: false, heldByJob: false, acceptsInstruction: nil)
        ], requests: []))
  }

  func testAStartIsListedWhileItRunsAndOnlyItsTabIsOnceItHasStarted() throws {
    let log = reopen()
    let gate = AsyncGate()
    let excerpt = String(repeating: "あ", count: 100)
    let sent = request("\n \n　\(excerpt)い\n一覧に載せる", source: "issue:12")
    var isFinished = false
    Task {
      _ = await self.run(sent, in: log) { progress in
        progress.setTitle("外から始める")
        progress.save(StartConversationReply(outcome: .unknown, tabId: Self.tabId))
        _ = await gate.wait()
        return StartConversationReply(outcome: .started, tabId: Self.tabId)
      }
      isFinished = true
    }
    pumpMain(until: { gate.hasEntered }, "始まらない")
    func row(_ state: String) -> RemoteState.Start {
      RemoteState.Start(
        startId: sent.requestId, workspaceId: sent.workspaceId, agent: "claude", state: state,
        startedAt: RemoteTimestamp(RemoteMac.date), promptExcerpt: excerpt, number: 12,
        title: "外から始める")
    }
    XCTAssertEqual(listed(by: log).starts, [row("starting")])
    XCTAssertEqual(listed(by: log).tabs.map(\.startId), [sent.requestId])
    XCTAssertEqual(listed(by: reopen()).starts, [row("unknown")], "始めている途中で落ちた")
    assertRefused(-32000) { try log.dismiss(sent.requestId) }

    gate.release()
    pumpMain(until: { isFinished }, "終わらない")
    for log in [log, reopen()] {
      XCTAssertEqual(listed(by: log).starts, [])
      XCTAssertEqual(listed(by: log).tabs.map(\.startId), [sent.requestId])
    }
    XCTAssertEqual(promptFiles(), [])
  }

  func testAStartThatDidNotStartStaysWithWhatWasSentUntilItIsDismissed() throws {
    let prompt = "直して\n\n理由も書く"
    let failedAt = RemoteTimestamp(RemoteMac.date + 5)
    for outcome in [StartConversationReply.Outcome.failed, .notStarted, .unknown] {
      let sent = request(prompt, source: "branch:feat")
      let expectedTime = outcome == .unknown ? nil : failedAt
      let reply = try start(
        sent, in: reopen(), as: outcome, "理由", stateChangedAt: expectedTime)
      let log = reopen()
      let row = try XCTUnwrap(listed(by: log).starts.first)
      XCTAssertEqual(row.startId, sent.requestId)
      XCTAssertEqual(row.state, outcome.rawValue)
      XCTAssertEqual(row.message, "理由")
      XCTAssertEqual(row.stateChangedAt, expectedTime)
      XCTAssertEqual(
        try log.content(of: sent.requestId), StartContent(prompt: prompt, source: "branch:feat"))
      let file = promptsFolder.appendingPathComponent(sent.requestId.uuidString).path
      let mode = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions]
      XCTAssertEqual(mode as? Int, 0o600)

      XCTAssertEqual(try log.dismiss(sent.requestId), reply)
      XCTAssertNil(try log.dismiss(sent.requestId))
      XCTAssertEqual(listed(by: reopen()).starts, [])
      XCTAssertEqual(promptFiles(), [])
      assertRefused(-32004) { try log.content(of: sent.requestId) }
      XCTAssertEqual(try start(sent, in: log, as: .started), reply, "消した後の送り直し")
    }
  }

  func testAnUnconfirmedStartLeavesWithItsPromptWhenItStartsLater() throws {
    let log = reopen()
    let sent = request()
    var progress: Progress?
    _ = try Support.awaitMain {
      try await self.run(sent, in: log) {
        progress = $0
        return StartConversationReply(outcome: .notStarted, tabId: Self.tabId)
      }.get()
    }
    XCTAssertEqual(listed(by: log).starts.map(\.state), ["not_started"])
    progress?.confirmStart()
    XCTAssertEqual(try start(sent, in: log, as: .started).outcome, .notStarted, "始まった後の送り直し")
    XCTAssertEqual(listed(by: reopen()).starts, [])
    XCTAssertEqual(listed(by: reopen()).tabs.map(\.startId), [sent.requestId])
    XCTAssertEqual(promptFiles(), [])
  }

  func testTheLatestTwentyStayWhateverIsRunningOrSentLater() throws {
    let log = reopen()
    let gate = AsyncGate()
    let running = request()
    var isFinished = false
    Task {
      _ = await self.run(running, in: log) { _ in
        _ = await gate.wait()
        return StartConversationReply(outcome: .started)
      }
      isFinished = true
    }
    pumpMain(until: { gate.hasEntered }, "始まらない")
    let ended = (0..<21).map { _ in request() }
    for sent in ended { try start(sent, in: log) }
    for _ in 0..<200 { _ = try reply(to: key(), in: log) }

    let kept = Set(([running] + ended.dropFirst()).map(\.requestId))
    XCTAssertEqual(Set(listed(by: log).starts.map(\.startId)), kept)
    XCTAssertEqual(promptFiles(), Set(kept.map(\.uuidString)))
    gate.release()
    pumpMain(until: { isFinished }, "終わらない")
  }

  func testNothingStartsWhenThePromptCannotBeSaved() throws {
    try Data().write(to: promptsFolder)
    let log = reopen()
    let sent = request()
    assertRefused(-32000) { try start(sent, in: log) }
    XCTAssertEqual(starts, 0)
    XCTAssertEqual(listed(by: log).starts, [])
    try FileManager.default.removeItem(at: promptsFolder)
    XCTAssertEqual(try start(sent, in: log, as: .started).outcome, .started)
  }

  func testAPromptWithoutARowIsRemovedWhenOrbeOpens() throws {
    let sent = request()
    try start(sent, in: reopen())
    try Data().write(to: promptsFolder.appendingPathComponent(UUID().uuidString))
    _ = reopen()
    XCTAssertEqual(promptFiles(), [sent.requestId.uuidString])
  }
}
