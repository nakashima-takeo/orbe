import Foundation
import OrbeSessionLog
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension TabEventEmitTests {
  func makeBackgroundController(
    bgRoot: String = "/tmp/proj",
    tabs: [TabState] = [TabState(cwd: "/tmp/proj", agent: nil, explicitTitle: nil)],
    extraWorkspaces: [WorkspaceState] = [],
    homeWorkspaceId: UUID? = nil
  ) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "empty", rootPath: "/tmp", activeTab: 0, tabs: []),
        WorkspaceState(name: "bg", rootPath: bgRoot, activeTab: 0, tabs: tabs),
      ] + extraWorkspaces,
      homeWorkspaceId: homeWorkspaceId)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController()
  }

  private func listTabTitle(_ wc: WindowController, tabId: Int) throws -> String? {
    let rows = try wc.controlListTabs(workspaceId: nil).get()
    return rows.first { ($0["tabId"] as? Int) == tabId }?["title"] as? String
  }

  func testDisplayTitleMaskingSuppressesLowerTierTitleEvents() throws {
    let wc = try makeBackgroundController()
    wc.sessionTitleTracker?.stop()
    let tab = try XCTUnwrap(wc.workspaces[1].tabs.first)
    let id = SessionEvent.Agent(command: "claude", sessionId: "s-1")!
    setReportedState(tab, "working", command: "claude", sessionId: "s-1")
    let w = armWait(id: 1, kinds: ["title"], tabId: tab.id)

    tab.terminalBody!.applySessionTitle(.found("Session A"), for: id)
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "Session A")

    _ = armWait(id: 2, kinds: ["title"], tabId: tab.id)
    tab.report(.title("✳ raw"))
    tab.report(.pwd("/tmp/proj/sub"))
    w.barrier()

    tab.explicitTitle = "Manual"
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "Manual")

    _ = armWait(id: 3, kinds: ["title"], tabId: tab.id)
    tab.terminalBody!.applySessionTitle(.found("Session B"), for: id)
    w.barrier()

    tab.explicitTitle = nil
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "Session B")

    _ = armWait(id: 4, kinds: ["title"], tabId: tab.id)
    tab.terminalBody!.applySessionTitle(.absent, for: id)
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "✳ raw")
  }

  func testClearEmitsSingleDerivedTitleAfterClosedLogAndMatchesListTabs() throws {
    let wc = try makeBackgroundController(bgRoot: "/tmp/proj")
    wc.sessionTitleTracker?.stop()
    let tab = try XCTUnwrap(wc.workspaces[1].tabs.first)
    let id = SessionEvent.Agent(command: "claude", sessionId: "s-1")!
    wc.deliverReport(
      tab: tab, report: AgentHookReport(agent: "claude", state: "working", sessionId: "s-1"))
    tab.report(.title("✳ raw"))
    tab.terminalBody!.applySessionTitle(.found("Chat Title"), for: id)
    XCTAssertEqual(try listTabTitle(wc, tabId: tab.id), "Chat Title")

    let w = armWait(id: 1, kinds: ["title"], tabId: tab.id)
    // CLI がタイトルを空にすると、端末ホストは作業フォルダーのパスを知らせる。
    tab.report(.title("/tmp/proj"))
    wc.deliverReport(
      tab: tab,
      report: AgentHookReport(
        agent: "claude", state: "clear", sessionId: nil, message: nil, reason: "logout"))

    XCTAssertEqual(wc.sessionLog.lastEvent(sessionId: "s-1")?.closeTitle, "Chat Title")
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "proj")
    XCTAssertEqual(try listTabTitle(wc, tabId: tab.id), "proj")

    tab.report(.pwd("/tmp/proj/src/app"))
    tab.report(.title("/tmp/proj/src/app"))
    XCTAssertEqual(try listTabTitle(wc, tabId: tab.id), "p/s/app")
  }

  func testPwdEmitsBeforeTitleAndSetWorkspaceDirEmitsBackgroundTitle() throws {
    let wc = try makeBackgroundController(
      bgRoot: "/tmp/proj",
      tabs: [
        TabState(
          cwd: "/tmp/proj/src/app",
          agent: AgentSession(command: "claude", sessionId: "s-bg"), explicitTitle: nil)
      ])
    let tab = try XCTUnwrap(wc.workspaces[1].tabs.first)
    let w = armWait(id: 1, kinds: ["pwd", "title"], tabId: tab.id)
    tab.report(.pwd("/tmp/proj/src/web"))
    let first = try XCTUnwrap(event(w.nextResponse()))
    XCTAssertEqual(first["kind"] as? String, "pwd")
    XCTAssertEqual(first["value"] as? String, "/tmp/proj/src/web")
    let firstSeq = try XCTUnwrap(first["seq"] as? Int)

    w.send([
      "jsonrpc": "2.0", "id": 2, "method": "wait_for_event",
      "params": ["kinds": ["pwd", "title"], "tabId": tab.id, "after": firstSeq],
    ])
    let second = try XCTUnwrap(event(w.nextResponse()))
    XCTAssertEqual(second["kind"] as? String, "title")
    XCTAssertEqual(second["value"] as? String, "p/s/web")

    _ = armWait(id: 3, kinds: ["title"], tabId: tab.id)
    wc.setWorkspaceDir(1, to: "/tmp/proj/src")
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "s/web")
    XCTAssertEqual(try listTabTitle(wc, tabId: tab.id), "s/web")
  }

  func testEnsureHomeResyncsBaselineSilentlyAndClosedTabsStaySilent() throws {
    let homeId = UUID()
    let oldHome = "/tmp/old-home"
    let homeState = WorkspaceState(
      name: "Home", rootPath: oldHome, activeTab: 0,
      tabs: [TabState(cwd: oldHome, agent: nil, explicitTitle: nil)], id: homeId)
    let w = armWait(id: 1, kinds: ["title"], tabId: nil)
    let wc = try makeBackgroundController(extraWorkspaces: [homeState], homeWorkspaceId: homeId)
    w.barrier()

    let homeTab = try XCTUnwrap(wc.workspaces[2].tabs.first)
    XCTAssertNotEqual(homeTab.displayTitle(workspaceRoot: wc.workspaces[2].rootPath), "old-home")
    homeTab.report(.title("old-home"))
    XCTAssertEqual(
      event(w.nextResponse())?["value"] as? String, "old-home",
      "基準が再同期されていれば旧ベース名への変更も実変化として発火する")

    let bgWorkspace = wc.workspaces[1]
    let bgTab = try XCTUnwrap(bgWorkspace.tabs.first)
    wc.closeTab(homeTab, origin: .controlAPI)
    withExtendedLifetime(bgWorkspace) {
      wc.closeWorkspace(1, origin: .controlAPI)
      _ = armWait(id: 2, kinds: ["title"], tabId: nil)
      homeTab.report(.title("after-tab-close"))
      bgTab.report(.title("after-ws-close"))
      w.barrier()
    }
  }

  func testOsc7PwdUpdateClearsFallbackTitleSilentlyWithoutDroppingAppTitle() throws {
    let wc = try makeBackgroundController(
      bgRoot: "/tmp/proj",
      tabs: [TabState(cwd: "/tmp/proj/aa/app", agent: nil, explicitTitle: nil)])
    let tab = try XCTUnwrap(wc.workspaces[1].tabs.first)
    tab.report(.pwd("/tmp/proj/aa/app"))
    tab.report(.title("/tmp/proj/aa/app"))

    let w = armWait(id: 1, kinds: ["title"], tabId: tab.id)
    tab.report(.pwd("/tmp/proj/ab/app"))
    w.barrier()
    XCTAssertEqual(tab.terminalBody!.title, "", "旧 pwd 同値のフォールバックタイトルは無音消去される")

    tab.report(.title("vim"))
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "vim")
    _ = armWait(id: 2, kinds: ["title"], tabId: tab.id)
    tab.report(.pwd("/tmp/proj/other"))
    w.barrier()
    XCTAssertEqual(tab.terminalBody!.title, "vim")
    XCTAssertEqual(try listTabTitle(wc, tabId: tab.id), "vim")

    tab.report(.title("/tmp/proj/other"))
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "p/other")
    let longDir = String(repeating: "a", count: 260)
    let longPwd = "/tmp/proj/deep/\(longDir)"
    _ = armWait(id: 3, kinds: ["pwd", "title"], tabId: tab.id)
    tab.report(.pwd(longPwd))
    let pwdEvent = try XCTUnwrap(event(w.nextResponse()))
    XCTAssertEqual(pwdEvent["kind"] as? String, "pwd")
    XCTAssertEqual(pwdEvent["value"] as? String, longPwd)
    let pwdSeq = try XCTUnwrap(pwdEvent["seq"] as? Int)
    w.send([
      "jsonrpc": "2.0", "id": 4, "method": "wait_for_event",
      "params": ["kinds": ["pwd", "title"], "tabId": tab.id, "after": pwdSeq],
    ])
    let titleEvent = try XCTUnwrap(event(w.nextResponse()))
    let expectedDerived = "p/d/\(longDir)"
    XCTAssertEqual(titleEvent["kind"] as? String, "title")
    XCTAssertEqual(titleEvent["value"] as? String, expectedDerived)
    XCTAssertEqual(try listTabTitle(wc, tabId: tab.id), expectedDerived)
  }

  func testRestoredDormantTabResolvesAutomaticallyAndReportAgentRefreshesLiveTab() throws {
    let roots = try XCTUnwrap(AgentSessionTitleReader.rootsOverride)
    try FileManager.default.createDirectory(
      at: roots.agyAnnotationsDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: roots.claudeProjectsDir, withIntermediateDirectories: true)
    try Data("title: \"Restored Agy\"\n".utf8).write(
      to: roots.agyAnnotationsDir.appendingPathComponent("ag-r.pbtxt"))
    try Data("{\"id\":\"cx-1\",\"thread_name\":\"Codex Initial\"}\n".utf8).write(
      to: roots.codexSessionIndexURL)

    let wc = try makeBackgroundController(tabs: [
      TabState(
        cwd: "/tmp/proj", agent: AgentSession(command: "agy", sessionId: "ag-r"),
        explicitTitle: nil),
      TabState(cwd: "/tmp/proj", agent: nil, explicitTitle: nil),
      TabState(cwd: "/tmp/proj", agent: nil, explicitTitle: nil),
    ])
    let dormant = wc.workspaces[1].tabs[0]
    let codexTab = wc.workspaces[1].tabs[1]
    let claudeTab = wc.workspaces[1].tabs[2]

    pumpMain(
      until: { dormant.displayTitle(workspaceRoot: "/tmp/proj") == "Restored Agy" },
      "休眠タブが起動復元で自動解決される")
    XCTAssertEqual(try listTabTitle(wc, tabId: dormant.id), "Restored Agy")

    wc.deliverReport(
      tab: codexTab, report: AgentHookReport(agent: "codex", state: "working", sessionId: "cx-1"))
    wc.deliverReport(
      tab: claudeTab,
      report: AgentHookReport(agent: "claude", state: "working", sessionId: "cl-live"))
    wc.flushChrome()
    pumpMain(
      until: { codexTab.displayTitle(workspaceRoot: "/tmp/proj") == "Codex Initial" },
      "初回 sessionId 確定の reconcile 完了")

    let otherDir = roots.claudeProjectsDir.appendingPathComponent("-other-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    try Data("{\"type\":\"ai-title\",\"aiTitle\":\"Claude Done\"}\n".utf8).write(
      to: otherDir.appendingPathComponent("cl-live.jsonl"), options: .atomic)

    let w = armWait(id: 1, kinds: ["title"], tabId: claudeTab.id)
    wc.deliverReport(
      tab: claudeTab, report: AgentHookReport(agent: "claude", state: "done", sessionId: "cl-live"))

    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "Claude Done")
    XCTAssertEqual(try listTabTitle(wc, tabId: claudeTab.id), "Claude Done")
  }
}
