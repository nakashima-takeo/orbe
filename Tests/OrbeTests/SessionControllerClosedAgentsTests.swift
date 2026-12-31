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

  private func headings(_ session: SessionController) -> [String]? {
    session.closedAgentItems()?.map(\.heading)
  }

  func testRecordsAreReadAtStartAndOnlyConversationsKnownToBeEmptyAreLeftOut() throws {
    try writeHistory([("talked", "頼みごと"), ("talked", "続き"), ("commands", "/clear")])
    let title = #"{"type":"ai-title","aiTitle":"会話名","sessionId":"talked"}"#
    let transcript = roots.claudeProjectsDir.appendingPathComponent("-tmp/talked.jsonl")
    try FileManager.default.createDirectory(
      at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(title.utf8).write(to: transcript)

    let session = try start(closed: [
      ("claude", "talked"), ("claude", "commands"), ("claude", "never-sent"), ("agy", "unreadable"),
    ])
    XCTAssertNil(session.closedAgentItems(), "読み終わるまでは何も並べない")
    pumpMain(until: { session.closedAgentItems() != nil }, "起動時の読み取り")

    XCTAssertEqual(headings(session), ["会話名", "閉じた時点の名前"])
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
}
