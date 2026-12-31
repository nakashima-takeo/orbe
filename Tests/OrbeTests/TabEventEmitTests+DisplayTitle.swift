import Foundation
import OrbeSessionLog
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension TabEventEmitTests {
  func startWithBackgroundWorkspace(
    bgRoot: String = "/tmp/proj",
    tabs: [TabState] = [TabState(cwd: "/tmp/proj", agent: nil, explicitTitle: nil)],
    extraWorkspaces: [WorkspaceState] = [],
    homeWorkspaceId: UUID? = nil
  ) throws -> SessionController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "empty", rootPath: "/tmp", activeTab: 0, tabs: []),
        WorkspaceState(name: "bg", rootPath: bgRoot, activeTab: 0, tabs: tabs),
      ] + extraWorkspaces,
      homeWorkspaceId: homeWorkspaceId)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let session = SessionController()
    session.start()
    return session
  }

  private func listTabTitle(_ session: SessionController, tabId: Int) throws -> String? {
    let rows = try session.controlListTabs(workspaceId: nil).get()
    return rows.first { ($0["tabId"] as? Int) == tabId }?["title"] as? String
  }

  func testDisplayTitleMaskingSuppressesLowerTierTitleEvents() throws {
    let session = try startWithBackgroundWorkspace()
    session.sessionTitleTracker.stop()
    let tab = try XCTUnwrap(session.workspaces[1].tabs.first)
    let id = SessionEvent.Agent(command: "claude", sessionId: "s-1")!
    setReportedState(tab, "working", sessionId: "s-1")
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
    let session = try startWithBackgroundWorkspace(bgRoot: "/tmp/proj")
    session.sessionTitleTracker.stop()
    let tab = try XCTUnwrap(session.workspaces[1].tabs.first)
    let id = SessionEvent.Agent(command: "claude", sessionId: "s-1")!
    setReportedState(tab, "working", sessionId: "s-1")
    tab.report(.title("✳ raw"))
    tab.terminalBody!.applySessionTitle(.found("Chat Title"), for: id)
    XCTAssertEqual(try listTabTitle(session, tabId: tab.id), "Chat Title")

    let w = armWait(id: 1, kinds: ["title"], tabId: tab.id)
    // CLI がタイトルを空にすると、端末ホストは作業フォルダーのパスを知らせる。
    tab.report(.title("/tmp/proj"))
    tab.terminalBody!.applyReport(
      AgentHookReport(
        agent: "claude", state: "clear", sessionId: nil, message: nil, reason: "logout"))

    XCTAssertEqual(session.sessionLog.lastEvent(sessionId: "s-1")?.closeTitle, "Chat Title")
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "proj")
    XCTAssertEqual(try listTabTitle(session, tabId: tab.id), "proj")

    tab.report(.pwd("/tmp/proj/src/app"))
    tab.report(.title("/tmp/proj/src/app"))
    XCTAssertEqual(try listTabTitle(session, tabId: tab.id), "p/s/app")
  }

  func testPwdEmitsBeforeTitleAndSetWorkspaceDirEmitsBackgroundTitle() throws {
    let session = try startWithBackgroundWorkspace(
      bgRoot: "/tmp/proj",
      tabs: [
        TabState(
          cwd: "/tmp/proj/src/app",
          agent: AgentSession(command: "claude", sessionId: "s-bg"), explicitTitle: nil)
      ])
    let tab = try XCTUnwrap(session.workspaces[1].tabs.first)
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
    session.setWorkspaceDir(1, to: "/tmp/proj/src")
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "s/web")
    XCTAssertEqual(try listTabTitle(session, tabId: tab.id), "s/web")
  }

  func testEnsureHomeResyncsBaselineSilently() throws {
    let homeId = UUID()
    let oldHome = "/tmp/old-home"
    let homeState = WorkspaceState(
      name: "Home", rootPath: oldHome, activeTab: 0,
      tabs: [TabState(cwd: oldHome, agent: nil, explicitTitle: nil)], id: homeId)
    let w = armWait(id: 1, kinds: ["title"], tabId: nil)
    let session = try startWithBackgroundWorkspace(
      extraWorkspaces: [homeState], homeWorkspaceId: homeId)
    w.barrier()

    let homeTab = try XCTUnwrap(session.workspaces[2].tabs.first)
    XCTAssertNotEqual(
      homeTab.displayTitle(workspaceRoot: session.workspaces[2].rootPath), "old-home")
    homeTab.report(.title("old-home"))
    XCTAssertEqual(
      event(w.nextResponse())?["value"] as? String, "old-home",
      "基準が再同期されていれば旧ベース名への変更も実変化として発火する")
  }

  func testOsc7PwdUpdateClearsFallbackTitleSilentlyWithoutDroppingAppTitle() throws {
    let session = try startWithBackgroundWorkspace(
      bgRoot: "/tmp/proj",
      tabs: [TabState(cwd: "/tmp/proj/aa/app", agent: nil, explicitTitle: nil)])
    let tab = try XCTUnwrap(session.workspaces[1].tabs.first)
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
    XCTAssertEqual(try listTabTitle(session, tabId: tab.id), "vim")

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
    XCTAssertEqual(try listTabTitle(session, tabId: tab.id), expectedDerived)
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

    let session = try startWithBackgroundWorkspace(tabs: [
      TabState(
        cwd: "/tmp/proj", agent: AgentSession(command: "agy", sessionId: "ag-r"),
        explicitTitle: nil),
      TabState(cwd: "/tmp/proj", agent: nil, explicitTitle: nil),
      TabState(cwd: "/tmp/proj", agent: nil, explicitTitle: nil),
    ])
    let dormant = session.workspaces[1].tabs[0]
    let codexTab = session.workspaces[1].tabs[1]
    let claudeTab = session.workspaces[1].tabs[2]

    pumpMain(
      until: { dormant.displayTitle(workspaceRoot: "/tmp/proj") == "Restored Agy" },
      "休眠タブが起動復元で自動解決される")
    XCTAssertEqual(try listTabTitle(session, tabId: dormant.id), "Restored Agy")

    setReportedState(codexTab, "working", command: "codex", sessionId: "cx-1")
    setReportedState(claudeTab, "working", sessionId: "cl-live")
    pumpMain(
      until: { codexTab.displayTitle(workspaceRoot: "/tmp/proj") == "Codex Initial" },
      "初回 sessionId 確定の reconcile 完了")

    let otherDir = roots.claudeProjectsDir.appendingPathComponent("-other-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    try Data("{\"type\":\"ai-title\",\"aiTitle\":\"Claude Done\"}\n".utf8).write(
      to: otherDir.appendingPathComponent("cl-live.jsonl"), options: .atomic)

    let w = armWait(id: 1, kinds: ["title"], tabId: claudeTab.id)
    setReportedState(claudeTab, "done", sessionId: "cl-live")

    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "Claude Done")
    XCTAssertEqual(try listTabTitle(session, tabId: claudeTab.id), "Claude Done")
  }
}
