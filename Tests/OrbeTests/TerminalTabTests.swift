import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class TerminalTabTests: OrbeTestCase {
  func testCloseTabKeyOnTheTerminalClosesTheTab() throws {
    let wc = WindowController(terminals: TabTerminalsFake())
    let tab = try XCTUnwrap(wc.activeTab)
    wc.surfaceView(of: tab)!.perform(.closeTab)
    nextTurn()
    XCTAssertNil(wc.session.controlResolveTab(tab.id), "⌘W はタブを閉じる")
  }

  func testPwdChangeForwardsOnlyOnRealChange() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    var fired = 0
    tab.onEvent = { event in
      if case .pwd = event { fired += 1 }
    }
    tab.report(.pwd("/work"))
    tab.report(.pwd("/work"))
    XCTAssertEqual(fired, 1)
    XCTAssertEqual(tab.cwd, "/work", "実効 cwd は報告値が勝つ")
  }

  func testTitleChangeForwardsOnlyOnRealChange() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    var fired = 0
    tab.onEvent = { event in
      if case .titleChanged = event { fired += 1 }
    }
    tab.report(.title("vim"))
    tab.report(.title("vim"))
    XCTAssertEqual(fired, 1)
  }

  func testAgentSlotChangeFiresAgentChanged() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    var fired = 0
    tab.onEvent = { event in
      if case .agentChanged = event { fired += 1 }
    }
    let at = Date(timeIntervalSince1970: 1000)
    setReportedState(tab, "working", at: at)
    setReportedState(tab, "working", at: at)
    XCTAssertEqual(fired, 1)
    setReportedState(tab, "working", at: at, message: AgentMessage(text: "x", source: "tool"))
    XCTAssertEqual(fired, 2, "文言の更新はスロットの変化")
  }

  func testDisplayTitleExplicitWins() {
    let tab = WorkspaceTab.alone(cwd: "/Users/me/proj/src")
    tab.report(.title("vim"))
    tab.explicitTitle = "build"
    XCTAssertEqual(
      tab.displayTitle(workspaceRoot: "/Users/me/proj"), "build", "① explicitTitle が最優先")
  }

  func testDisplayTitleEmptyExplicitFallsThrough() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.report(.title("vim"))
    tab.explicitTitle = ""
    XCTAssertEqual(tab.displayTitle(workspaceRoot: nil), "vim", "空の explicitTitle は無視し ③ へ")
  }

  func testDisplayTitleIgnoresPwdFallbackTitle() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.report(.pwd("/Users/me/proj/src/app"))
    tab.report(.title("/Users/me/proj/src/app"))
    XCTAssertEqual(
      tab.displayTitle(workspaceRoot: "/Users/me/proj"), "p/s/app",
      "title == 報告された pwd（pwd フォールバック）は ③ にせず ④ で圧縮")
  }

  func testDisplayTitleIgnoresLaunchDirectoryTitleWhilePwdIsUnreported() {
    let tab = WorkspaceTab.alone(cwd: "/Users/me/proj/src/app")
    tab.report(.title("/Users/me/proj/src/app"))
    XCTAssertEqual(tab.displayTitle(workspaceRoot: "/Users/me/proj"), "p/s/app")
  }

  func testDisplayTitleKeepsAppTitleDifferingFromPwd() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.report(.pwd("/Users/me/proj/src/app"))
    tab.report(.title("vim"))
    XCTAssertEqual(
      tab.displayTitle(workspaceRoot: "/Users/me/proj"), "vim",
      "title != 報告された pwd は本物のアプリタイトル → ③")
  }

  func testTabStateCarriesCwdSessionAndExplicitTitle() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.report(.pwd("/work"))
    tab.explicitTitle = "api"
    let session = AgentSession(command: "claude", sessionId: "s-1")
    setReportedState(tab, "idle", sessionId: "s-1")
    XCTAssertEqual(
      tab.tabState(),
      .terminal(cwd: "/work", agent: session, explicitTitle: "api", id: tab.id))
  }

  func testRestoringStateSeedsDormantSlotAndTitle() {
    let state = TabState(
      cwd: "/work", agent: AgentSession(command: "claude", sessionId: "s-1"), explicitTitle: "api")
    let tab = WorkspaceTab.alone(restoring: state, resumeSpawn: { _, _ in nil })
    XCTAssertEqual(tab.terminalBody!.launch.cwd, "/work")
    XCTAssertEqual(tab.explicitTitle, "api")
    XCTAssertTrue(tab.terminalBody!.isDormant)
    XCTAssertFalse(tab.activated)
  }

  func testAResumeIsResolvedForTheFolderTheShellStartsIn() {
    var folders: [String] = []
    let tab = WorkspaceTab.alone(
      restoring: TabState(
        cwd: "/work", agent: AgentSession(command: "agy", sessionId: "s-1"), explicitTitle: nil),
      resumeSpawn: { _, folder in
        folders.append(folder)
        return ("agy --conversation s-1", [:])
      })
    tab.recordMaterializationStarted()
    tab.terminalBody?.terminal.onEvent?(.pwd("/work-feature"))
    _ = tab.returnToDormant(with: TabTerminalFake())
    tab.recordMaterializationStarted()
    XCTAssertEqual(folders, ["/work", "/work-feature"])
  }
}
