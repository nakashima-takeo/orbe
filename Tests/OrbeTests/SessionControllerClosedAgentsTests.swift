import Foundation
import OrbeSessionLog
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class SessionControllerClosedAgentsTests: OrbeTestCase {
  private var roots: AgentRecordRoots!

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    _ = try stageFakeAgent("claude")
    let override = try XCTUnwrap(AgentRecordRoots.override)
    roots = try makeAgentRecordRoots(
      in: override.claudeHistoryURL.deletingLastPathComponent().deletingLastPathComponent())
    XCTAssertEqual(roots, override)
  }

  private func start(closed: [(command: String, id: String)] = []) throws -> SessionController {
    let tab = TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)
    try JSONEncoder().encode(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [tab])])
    ).write(to: workspacesFile())
    let lines = try closed.enumerated().map { offset, agent in
      try SessionLogWriter.encodeLine(
        SessionEvent(
          ts: Date().addingTimeInterval(-TimeInterval(offset) - 60),
          kind: .closed(origin: .gesture, reason: nil, title: "閉じた時点の名前"),
          workspace: .init(name: "main", rootPath: "/tmp"), cwd: "/tmp",
          agent: try XCTUnwrap(
            SessionEvent.Agent(command: agent.command, sessionId: agent.id))))
    }
    try Data(lines.joined()).write(to: try XCTUnwrap(AgentSessionLog.fileURL))
    let session = SessionController()
    session.start()
    return session
  }

  private func writeHistory(_ rows: [(id: String, text: String)]) throws {
    let lines = rows.map {
      #"{"display":"\#($0.text)","timestamp":1790000000000,"sessionId":"\#($0.id)"}"#
    }
    try Data(lines.joined(separator: "\n").utf8).write(to: roots.claudeHistoryURL)
  }

  private func writeTitle(_ title: String, _ id: String, followedBy rest: String = "") throws {
    let transcript = roots.claudeProjectsDir.appendingPathComponent("-tmp/\(id).jsonl")
    try FileManager.default.createDirectory(
      at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
    let row = #"{"type":"ai-title","aiTitle":"\#(title)","sessionId":"\#(id)"}"#
    try Data("\(row)\n\(rest)".utf8).write(to: transcript)
  }

  private func headings(_ session: SessionController) -> [String]? {
    session.closedAgentItems()?.map(\.heading)
  }

  func testRecordsAreReadAtStartAndOnlyConversationsKnownToBeEmptyAreLeftOut() throws {
    try writeHistory([("talked", "頼みごと"), ("talked", "続き"), ("commands", "/clear")])
    try writeTitle("会話名", "talked", followedBy: String(repeating: "x", count: 1_100_000))
    try writeTitle("名前だけの会話", "titled")

    let session = try start(closed: [
      ("claude", "talked"), ("claude", "titled"), ("claude", "commands"), ("claude", "never-sent"),
      ("agy", "unreadable"),
    ])
    XCTAssertNil(session.closedAgentItems(), "読み終わるまでは何も並べない")
    pumpMain(until: { session.closedAgentItems() != nil }, "起動時の読み取り")

    XCTAssertEqual(headings(session), ["会話名", "名前だけの会話", "閉じた時点の名前"])
    let talked = try XCTUnwrap(session.closedAgentItems()?.first)
    XCTAssertEqual(talked.sentMessages?.all.map(\.text), ["頼みごと", "続き"])
  }

  func testAConversationIsListedWhenItClosesAndThenShowsWhatWasSent() throws {
    let session = try start()
    XCTAssertEqual(headings(session), [], "読む会話が無ければ、起動してすぐ並べられる")
    let tab = try XCTUnwrap(session.current.tabs.first)
    tab.terminalBody?.applyReport(
      AgentHookReport(agent: "claude", state: "idle", sessionId: "s-1"))
    try writeHistory([("s-1", "頼みごと")])

    session.closeTab(tab, origin: .gesture)
    XCTAssertEqual(session.closedAgentItems()?.count, 1, "読み終わる前から並ぶ")
    XCTAssertNil(session.closedAgentItems()?.first?.sentMessages)
    pumpMain(until: { headings(session) == ["頼みごと"] }, "閉じた会話の読み取り")
  }

  @MainActor
  func testAHarnessConversationShowsWhatTheUserSentEachTimeItCloses() throws {
    let session = try start()
    let store = session.harnessRuntime.conversationStore
    let id = UUID().uuidString
    func item(_ kind: HarnessDeliveryKind, _ text: String) -> HarnessDeliveredItem {
      HarnessDeliveredItem(kind: kind, summary: text, shown: text)
    }
    func close(
      after root: [HarnessDeliveredItem], child: [HarnessDeliveredItem], turn: Int
    ) {
      let at = Date(timeIntervalSince1970: 1_800_000_000 + TimeInterval(turn))
      XCTAssertTrue(
        store.syncConversation(
          .init(
            conversationId: id, cwd: "/tmp", workspaceId: UUID(), workspaceRootPath: "/tmp",
            title: "題", createdAt: at, updatedAt: at, clearClosure: true,
            sessions: [
              .init(
                id: "s1", seq: 1, kind: .codex, parentId: nil, agent: nil, agentSource: nil,
                model: nil, agentSessionId: "agent-s1", startSeq: turn,
                newEntries: [.delivered(items: root)]),
              .init(
                id: "s2", seq: 2, kind: .codex, parentId: "s1", agent: nil, agentSource: nil,
                model: nil, agentSessionId: "agent-s2", startSeq: turn,
                newEntries: [.delivered(items: child)]),
            ])))
      XCTAssertTrue(store.markClosed(id: id, closure: .init(closedAt: at, origin: .gesture)))
    }
    func sent() -> [String]? {
      session.closedAgentItems()?.first?.sentMessages?.all.map(\.text)
    }

    close(
      after: [item(.human, "頼みごと"), item(.childDone, "子の結果"), item(.skill, "/check 差分")],
      child: [item(.fromParent, "親の指示"), item(.human, "子への返事")], turn: 0)
    XCTAssertEqual(sent(), ["頼みごと", "/check 差分"])

    close(after: [item(.human, "続き")], child: [item(.human, "子への続き")], turn: 1)
    XCTAssertEqual(sent(), ["頼みごと", "/check 差分", "続き"], "続けてから閉じた会話は読み直す")
  }
}
