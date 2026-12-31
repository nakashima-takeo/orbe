import AppKit
import OrbeSessionLog
import OrbeTerminalWire
import XCTest

@testable import Orbe

final class WindowControllerRestoreSessionsTests: OrbeTestCase {
  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  private func restore(mainTabs: Int = 1) throws -> WindowController {
    let plain = TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp/main", activeTab: 0,
          tabs: Array(repeating: plain, count: mainTabs)),
        WorkspaceState(name: "bg", rootPath: "/tmp/bg", activeTab: 0, tabs: [plain]),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController()
  }

  private func closed(
    _ id: String, rootPath: String, name: String = "gone", cwd: String = "/tmp/x"
  ) throws -> SessionEvent {
    SessionEvent(
      ts: Date(), kind: .closed(origin: .process, reason: nil, title: nil),
      workspace: .init(name: name, rootPath: rootPath), cwd: cwd,
      agent: try XCTUnwrap(SessionEvent.Agent(command: "orbe-test-agent", sessionId: id)))
  }

  private func results(_ result: Result<Any, ControlError>) throws -> [[String: Any]] {
    try XCTUnwrap((result.get() as? [String: Any])?["results"] as? [[String: Any]])
  }

  func testRestoresIntoTheMatchingWorkspaceWithoutSelectingOrActivating() throws {
    let wc = try restore()
    let selected = try XCTUnwrap(wc.activeTab)
    wc.sessionLog.record(try closed("b-1", rootPath: "/tmp/bg", cwd: "/tmp/bg/src"))
    wc.sessionLog.record(try closed("m-1", rootPath: "/tmp/main"))

    let rows = try results(
      wc.session.controlRestoreSessions(sessionIds: ["b-1", "m-1"], openedByJob: false))

    XCTAssertEqual(rows.map { $0["status"] as? String }, ["restored", "restored"])
    XCTAssertEqual(workspaceUUID(rows[0]["workspaceId"]), wc.workspaces[1].id)
    let tab = try XCTUnwrap(wc.workspaces[1].tabs.last)
    XCTAssertEqual(rows[0]["tabId"] as? Int, tab.id)
    XCTAssertTrue(tab.terminalBody!.isDormant, "休眠チケットのまま（起こさない）")
    XCTAssertEqual(tab.cwd, "/tmp/bg/src")
    XCTAssertEqual(wc.store.screen.selectedTabIndex(in: wc.workspaces[1]), 0, "背景 WS の選択は動かさない")
    XCTAssertTrue(wc.activeTab === selected, "前面 WS の選択も動かさない")
    XCTAssertEqual(wc.activeWorkspace, 0, "前面化しない")
    XCTAssertEqual(wc.sessionLog.lastEvent(sessionId: "b-1")?.closeOrigin, .process, "復元では書かない")
  }

  func testRestoringIntoTheEmptyFrontWorkspaceShowsTheTab() throws {
    let wc = try restore(mainTabs: 0)
    XCTAssertTrue(wc.model.contentIsEmpty, "前提: 前面 WS は空表示")
    wc.sessionLog.record(try closed("m-1", rootPath: "/tmp/main"))

    _ = try results(wc.session.controlRestoreSessions(sessionIds: ["m-1"], openedByJob: false))

    let tab = try XCTUnwrap(wc.current.tabs.first)
    XCTAssertTrue(wc.activeTab === tab)
    XCTAssertEqual(
      wc.model.content.subviews.filter { !$0.isHidden }, [wc.faces(of: tab.group).view],
      "そのタブの連の器が見える")
    XCTAssertTrue(
      wc.faces(of: tab.group).view.shownFace?.view === wc.tabFace(of: tab)?.view, "器はそのタブの端末を見せる")
    XCTAssertFalse(wc.model.contentIsEmpty, "空表示の地を重ねない")
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: tab), "焦点はそのタブ")
  }

  func testCreatesTheWorkspaceFromTheLogWhenNoneMatches() throws {
    let wc = try restore()
    wc.sessionLog.record(try closed("n-1", rootPath: "/tmp/new", name: "newws"))

    let rows = try results(
      wc.session.controlRestoreSessions(sessionIds: ["n-1"], openedByJob: false))

    XCTAssertEqual(wc.regularWorkspaces.count, 3)
    let created = try XCTUnwrap(wc.workspaces.last)
    XCTAssertEqual(created.name, "newws")
    XCTAssertEqual(created.rootPath, "/tmp/new")
    XCTAssertEqual(created.tabs.count, 1)
    XCTAssertEqual(workspaceUUID(rows[0]["workspaceId"]), created.id)
    XCTAssertEqual(wc.activeWorkspace, 0, "作った workspace をアクティブ化しない")
  }

  func testStatusesAreIdempotentPerId() throws {
    let wc = try restore()
    wc.sessionLog.record(try closed("m-1", rootPath: "/tmp/main"))
    let live = try XCTUnwrap(wc.current.tabs.first)
    live.terminalBody!.applyReport(
      AgentHookReport(agent: "claude", state: "idle", sessionId: "live-1"))

    let rows = try results(
      wc.session.controlRestoreSessions(
        sessionIds: ["m-1", "m-1", "live-1", "nope"], openedByJob: false))

    XCTAssertEqual(
      rows.map { $0["status"] as? String },
      ["restored", "already-present", "already-present", "unknown"],
      "同一リクエスト内の重複は 2 枚目が already-present・live の id も already-present・ログに無い id は unknown")
    XCTAssertEqual(wc.current.tabs.count, 2, "1 枚だけ足す")
    XCTAssertEqual(
      try results(wc.session.controlRestoreSessions(sessionIds: ["m-1"], openedByJob: false))
        .first?[
          "status"] as? String,
      "already-present", "再実行は already-present（休眠チケットも present）")
  }
}
