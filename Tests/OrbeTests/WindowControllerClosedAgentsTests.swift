import AppKit
import OrbeSessionLog
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WindowControllerClosedAgentsTests: OrbeTestCase {
  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  private func restore() throws -> WindowController {
    _ = try stageFakeAgent("claude")
    let tmp = TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)
    let varTmp = TabState(cwd: "/var/tmp", agent: nil, explicitTitle: nil)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "main", rootPath: "/tmp/main", activeTab: 0, tabs: [tmp, varTmp]),
        WorkspaceState(name: "other", rootPath: "/tmp/other", activeTab: 0, tabs: [tmp]),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController()
  }

  private func closeAgentTab(
    _ wc: WindowController, in workspace: Int, id: String, origin: TabCloseOrigin
  ) throws {
    let opened = try XCTUnwrap(wc.session.openTab(workspaceIndex: workspace, cwd: "/tmp"))
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "idle", sessionId: id))
    wc.session.closeTab(tab, origin: origin)
  }

  func testPaletteListsOnlyTheActiveWorkspacesClosedAgents() throws {
    let wc = try restore()
    try closeAgentTab(wc, in: 0, id: "m-1", origin: .gesture)
    try closeAgentTab(wc, in: 1, id: "o-1", origin: .gesture)

    XCTAssertTrue(wc.handleWindowKeyCommand(.showClosedAgentsPalette))
    XCTAssertEqual(wc.presentedOverlay, .closedAgentsPalette)
    let palette = try XCTUnwrap(wc.model.closedAgentsPalette)
    XCTAssertEqual(palette.rows.map(\.item.anchorKey), ["terminal:m-1"])

    wc.dismissPalette()
    wc.session.switchWorkspace(to: 1)
    wc.showClosedAgentsPalette()
    XCTAssertEqual(
      wc.model.closedAgentsPalette?.rows.map(\.item.anchorKey), ["terminal:o-1"],
      "別 workspace では別の一覧")
  }

  func testEnterRestoresTheChosenOneAtItsRunsEndSelectsItAndRemovesItFromTheList() throws {
    let wc = try restore()
    try closeAgentTab(wc, in: 0, id: "m-1", origin: .controlAPI)
    try closeAgentTab(wc, in: 0, id: "m-2", origin: .controlAPI)
    XCTAssertEqual(wc.current.tabs.count, 2, "前提: 素のシェル 2 枚が残る")
    wc.session.select(0)

    wc.showClosedAgentsPalette()
    let palette = try XCTUnwrap(wc.model.closedAgentsPalette)
    XCTAssertEqual(
      palette.rows.map(\.item.anchorKey), ["terminal:m-2", "terminal:m-1"], "同じ事故の 2 件も平らに新しい順")
    palette.render.selected = 1
    palette.activate()

    XCTAssertEqual(wc.presentedOverlay, .none, "復元でパレットは閉じる")
    XCTAssertEqual(
      wc.current.tabs.map { $0.terminalBody!.agentSlot.session?.sessionId }, [nil, "m-1", nil],
      "戻るのは選んだ 1 件だけで、末尾ではなく同じ cwd の連（/tmp）の右端に足す")
    XCTAssertEqual(wc.store.screen.selectedTabIndex(in: wc.current), 1, "復元したタブを選択して起こす")
    XCTAssertEqual(wc.sessionLog.lastEvent(sessionId: "m-1")?.kind, .opened, "起床で opened が付く")
    XCTAssertTrue(wc.current.tabs[1].activated)

    wc.showClosedAgentsPalette()
    XCTAssertEqual(
      wc.model.closedAgentsPalette?.rows.map(\.item.anchorKey), ["terminal:m-2"], "戻ったものは一覧から消える")
  }

  func testEnterRestoresIntoAnEmptiedWorkspace() throws {
    let wc = try restore()
    try closeAgentTab(wc, in: 0, id: "m-1", origin: .gesture)
    for tab in wc.current.tabs { wc.closeTab(tab) }
    XCTAssertTrue(wc.current.tabs.isEmpty, "前提: 0 タブ（休眠）workspace")

    XCTAssertTrue(wc.handleWindowKeyCommand(.showClosedAgentsPalette), "0 タブでも開く")
    let palette = try XCTUnwrap(wc.model.closedAgentsPalette)
    XCTAssertEqual(palette.rows.map(\.item.anchorKey), ["terminal:m-1"])
    palette.activate()

    XCTAssertEqual(
      wc.current.tabs.map { $0.terminalBody!.agentSlot.session?.sessionId }, ["m-1"], "0 タブからも戻る")
    XCTAssertEqual(wc.store.screen.selectedTabIndex(in: wc.current), 0, "唯一のタブを指す")
    XCTAssertTrue(wc.current.tabs[0].activated, "選択して起こす")
  }

  func testPaletteFollowsATabThatClosesAndRecordsWrittenAfterwards() throws {
    let wc = try restore()
    let opened = try XCTUnwrap(wc.session.openTab(workspaceIndex: 0, cwd: "/tmp"))
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "idle", sessionId: "m-1"))
    wc.showClosedAgentsPalette()
    let palette = try XCTUnwrap(wc.model.closedAgentsPalette)
    XCTAssertTrue(palette.rows.isEmpty, "前提: 生きている同一性は出ない")
    let roots = try XCTUnwrap(AgentRecordRoots.override)
    func write(_ row: String, to record: URL) throws {
      try FileManager.default.createDirectory(
        at: record.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(row.utf8).write(to: record)
    }
    try write(
      #"{"display":"頼みごと","timestamp":1790000000000,"sessionId":"m-1"}"#,
      to: roots.claudeHistoryURL)

    wc.session.closeTab(tab, origin: .process)
    wc.flushChrome()

    XCTAssertEqual(wc.presentedOverlay, .closedAgentsPalette, "開いたまま")
    XCTAssertEqual(palette.rows.map(\.item.anchorKey), ["terminal:m-1"], "閉じた分が一覧に増える")
    pumpMain(
      until: { palette.rows.map(\.item.heading) == ["頼みごと"] }, "前提: 閉じたときの読み取りが終わる")

    wc.dismissPalette()
    try write(
      #"{"type":"ai-title","aiTitle":"会話名","sessionId":"m-1"}"#,
      to: roots.claudeProjectsDir.appendingPathComponent("-tmp/m-1.jsonl"))
    wc.showClosedAgentsPalette()
    pumpMain(
      until: { wc.model.closedAgentsPalette?.rows.map(\.item.heading) == ["会話名"] },
      "開き直した一覧に、閉じた後に付いた会話名が届く")
  }
}
