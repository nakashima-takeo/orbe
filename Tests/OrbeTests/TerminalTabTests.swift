import AppKit
import XCTest

@testable import Orbe

final class TerminalTabTests: OrbeTestCase {
  func testCloseFiresOnCloseCarryingOrigin() {
    for origin in [TabCloseOrigin.gesture, .process, .controlAPI] {
      let tab = WorkspaceTab.alone(cwd: "/tmp")
      let exp = expectation(description: "onClose fires for \(origin)")
      var received: TabCloseOrigin?
      tab.onClose = {
        received = $0
        exp.fulfill()
      }
      tab.close(origin: origin)
      XCTAssertNil(received, "閉鎖要求の中では発火しない（要求元が戻ってから）")
      wait(for: [exp], timeout: 1.0)
      XCTAssertEqual(received, origin, "close の発火源をそのまま上位へ渡す")
    }
  }

  func testCloseTabChromeActionRequestsWindowCommand() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    var received: [WindowCommand] = []
    tab.onWindowCommand = { received.append($0) }
    tab.surface!.perform(.closeTab)
    XCTAssertEqual(received, [.closeTab], "⌘W は window コマンドとして上位へ渡す")
  }

  func testPwdChangeForwardsOnlyOnRealChange() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    var fired = 0
    tab.terminalBody!.onPwdChange = { fired += 1 }
    tab.surface!.currentPwd = "/work"
    tab.surface!.currentPwd = "/work"
    XCTAssertEqual(fired, 1)
    XCTAssertEqual(tab.cwd, "/work", "実効 cwd は報告値が勝つ")
  }

  func testTitleChangeForwardsOnlyOnRealChange() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    var fired = 0
    tab.onTitleChange = { fired += 1 }
    tab.surface!.title = "vim"
    tab.surface!.title = "vim"
    XCTAssertEqual(fired, 1)
  }

  func testAgentSlotChangeFiresOnAgentStateChange() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    var fired = 0
    tab.terminalBody!.onAgentStateChange = { fired += 1 }
    let at = Date(timeIntervalSince1970: 1000)
    setReportedState(tab, "working", at: at)
    setReportedState(tab, "working", at: at)
    XCTAssertEqual(fired, 1)
    setReportedState(tab, "working", at: at, message: AgentMessage(text: "x", source: "tool"))
    XCTAssertEqual(fired, 2, "文言の更新はスロットの変化")
  }

  func testDisplayTitleExplicitWins() {
    let tab = WorkspaceTab.alone(cwd: "/Users/me/proj/src")
    tab.surface!.title = "vim"
    tab.explicitTitle = "build"
    XCTAssertEqual(
      tab.displayTitle(workspaceRoot: "/Users/me/proj"), "build", "① explicitTitle が最優先")
  }

  func testDisplayTitleEmptyExplicitFallsThrough() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.surface!.title = "vim"
    tab.explicitTitle = ""
    XCTAssertEqual(tab.displayTitle(workspaceRoot: nil), "vim", "空の explicitTitle は無視し ② へ")
  }

  func testDisplayTitleIgnoresPwdFallbackTitle() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.surface!.currentPwd = "/Users/me/proj/src/app"
    tab.surface!.title = "/Users/me/proj/src/app"
    XCTAssertEqual(
      tab.displayTitle(workspaceRoot: "/Users/me/proj"), "p/s/app",
      "title == currentPwd（pwd フォールバック）は ② にせず ③ で圧縮")
  }

  func testDisplayTitleKeepsAppTitleDifferingFromPwd() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.surface!.currentPwd = "/Users/me/proj/src/app"
    tab.surface!.title = "vim"
    XCTAssertEqual(
      tab.displayTitle(workspaceRoot: "/Users/me/proj"), "vim",
      "title != currentPwd は本物のアプリタイトル → ②")
  }

  func testTabStateCarriesCwdSessionAndExplicitTitle() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.surface!.currentPwd = "/work"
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
    let tab = WorkspaceTab.alone(restoring: state, resumeSpawn: { _ in nil })
    XCTAssertEqual(tab.surface!.initialCwd, "/work")
    XCTAssertEqual(tab.explicitTitle, "api")
    XCTAssertTrue(tab.terminalBody!.isDormant)
    XCTAssertFalse(tab.activated)
  }
}
