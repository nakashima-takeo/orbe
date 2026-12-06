import Foundation
import OrbeSessionLog
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `WindowController` 経由の `title` イベント・`list_tabs.title`・`closed.title`・
/// 休眠復元解決と hook 再読込が、`displayTitle` 単一基準で同期整合することを守る。
///
/// 壊れると何が起きるか。`wait_for_event(kinds: ["title"])` が手動名や会話名の裏の OSC 変化で誤発火する、
/// `clear` 時に残留 OSC が中間イベントへ漏れる／`⇧⌘T` の `closed.title` がフォルダ名へ潰れる、
/// `cwd` 変化で `.title` が `.pwd` より先に出る、`set_workspace_root` で背面横断索引が取り残される、
/// または復元した休眠タブに会話名が出ない。
extension TabEventEmitTests {
  private func makeBackgroundController(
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

  /// 上位の明示タイトル・会話名が勝っている間は下位タイトル変化で `title` イベントを発火せず、
  /// 上位を解除すると次の優先段のタイトルで 1 回発火する。
  func testDisplayTitleMaskingSuppressesLowerTierTitleEvents() throws {
    let wc = try makeBackgroundController()
    // 手動の applySessionTitle と裏の .absent 初回解決が競合しないよう停止する。
    wc.sessionTitleTracker?.stop()
    let tab = try XCTUnwrap(wc.workspaces[1].tabs.first)
    let id = SessionEvent.Agent(command: "claude", sessionId: "s-1")
    setReportedState(tab, "working", command: "claude", sessionId: "s-1")
    let w = armWait(id: 1, kinds: ["title"], tabId: tab.id)

    tab.applySessionTitle(.found("Session A"), for: id)
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "Session A")

    // 会話名が優先中の OSC / cwd 変化は無音。
    _ = armWait(id: 2, kinds: ["title"], tabId: tab.id)
    tab.surface.title = "✳ raw"
    tab.surface.currentPwd = "/tmp/proj/sub"
    w.barrier()

    // 明示タイトルで発火し、その間の会話名更新は無音。
    tab.explicitTitle = "Manual"
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "Manual")

    _ = armWait(id: 3, kinds: ["title"], tabId: tab.id)
    tab.applySessionTitle(.found("Session B"), for: id)
    w.barrier()

    // 明示解除で裏で更新済みの会話名へ、会話名不在で裏の OSC へ降りる。
    tab.explicitTitle = nil
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "Session B")

    _ = armWait(id: 4, kinds: ["title"], tabId: tab.id)
    tab.applySessionTitle(.absent, for: id)
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "✳ raw")
  }

  /// `clear` 時に `closed.title` へ旧会話名を記録した後、残留 OSC を挟まず `cwd` 派生名を 1 回だけ
  /// 同期 emit し、`list_tabs` の `title` も 4 段解決結果（`pwd` 同値 OSC 除外含む）と一致する。
  func testClearEmitsSingleDerivedTitleAfterClosedLogAndMatchesListTabs() throws {
    let wc = try makeBackgroundController(bgRoot: "/tmp/proj")
    // 手動の applySessionTitle と裏の .absent 初回解決が競合しないよう停止する。
    wc.sessionTitleTracker?.stop()
    let tab = try XCTUnwrap(wc.workspaces[1].tabs.first)
    let id = SessionEvent.Agent(command: "claude", sessionId: "s-1")
    wc.controlReportAgent(
      tab: tab, report: AgentHookReport(agent: "claude", state: "working", sessionId: "s-1"))
    tab.surface.title = "✳ stale"
    tab.applySessionTitle(.found("Chat Title"), for: id)
    XCTAssertEqual(try listTabTitle(wc, tabId: tab.id), "Chat Title")

    let w = armWait(id: 1, kinds: ["title"], tabId: tab.id)
    wc.controlReportAgent(
      tab: tab,
      report: AgentHookReport(
        agent: "claude", state: "clear", sessionId: nil, message: nil, reason: "logout"))

    XCTAssertEqual(wc.sessionLog.lastEvent(sessionId: "s-1")?.closeTitle, "Chat Title")
    XCTAssertEqual(
      event(w.nextResponse())?["value"] as? String, "proj",
      "残留 OSC（✳ stale）を中間 emit せず cwd 派生名へ直接戻る")
    XCTAssertEqual(try listTabTitle(wc, tabId: tab.id), "proj")

    // pwd 同値の OSC フォールバックは list_tabs にも出ない。
    tab.surface.currentPwd = "/tmp/proj/src/app"
    tab.surface.title = "/tmp/proj/src/app"
    XCTAssertEqual(try listTabTitle(wc, tabId: tab.id), "p/s/app")
  }

  /// `cwd` 変化では `.pwd` → `.title` の順で発火し、背景 workspace の `setWorkspaceDir` でも
  /// `title` を同期 emit して横断索引（`agentSessionTabs`）の表示名を追従させる。
  func testPwdEmitsBeforeTitleAndSetWorkspaceDirUpdatesBackgroundIndex() throws {
    let wc = try makeBackgroundController(
      bgRoot: "/tmp/proj",
      tabs: [
        TabState(
          cwd: "/tmp/proj/src/app",
          agent: AgentSession(command: "claude", sessionId: "s-bg"), explicitTitle: nil)
      ])
    let tab = try XCTUnwrap(wc.workspaces[1].tabs.first)
    wc.flushChrome()
    XCTAssertEqual(wc.agentSessionTabs.tabs["s-bg"]?.title, "p/s/app")

    let w = armWait(id: 1, kinds: ["pwd", "title"], tabId: tab.id)
    tab.surface.currentPwd = "/tmp/proj/src/web"
    let first = try XCTUnwrap(event(w.nextResponse()))
    XCTAssertEqual(first["kind"] as? String, "pwd")
    XCTAssertEqual(first["value"] as? String, "/tmp/proj/src/web")
    let firstSeq = try XCTUnwrap(first["seq"] as? Int)

    // `.title` は `.pwd` と同期連続で既に履歴へ積まれているため、barrier を挟まず即応答を読む。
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
    nextTurn()
    XCTAssertEqual(
      wc.agentSessionTabs.tabs["s-bg"]?.title, "s/web",
      "背景 workspace でも refreshChrome 経由で横断索引が追従する")
  }

  /// `ensureHome()` の `rootPath` 上書き後に基準タイトルが無音再同期され、
  /// タブ閉鎖・workspace 閉鎖後は `title` イベントを出さない。
  func testEnsureHomeResyncsBaselineSilentlyAndClosedTabsStaySilent() throws {
    let homeId = UUID()
    let oldHome = "/tmp/old-home"
    let homeState = WorkspaceState(
      name: "Home", rootPath: oldHome, activeTab: 0,
      tabs: [TabState(cwd: oldHome, agent: nil, explicitTitle: nil)], id: homeId)
    let w = armWait(id: 1, kinds: ["title"], tabId: nil)
    let wc = try makeBackgroundController(extraWorkspaces: [homeState], homeWorkspaceId: homeId)
    w.barrier()  // 起動復元＋ensureHome() 自体は title イベントを出さない

    let homeTab = try XCTUnwrap(wc.workspaces[2].tabs.first)
    // ensureHome() で rootPath が差し替わったため、現在の表示名は old-home（旧 root 完全一致）ではない。
    XCTAssertNotEqual(homeTab.displayTitle(workspaceRoot: wc.workspaces[2].rootPath), "old-home")
    homeTab.surface.title = "old-home"
    XCTAssertEqual(
      event(w.nextResponse())?["value"] as? String, "old-home",
      "基準が再同期されていれば旧ベース名への変更も実変化として発火する")

    // タブ閉鎖後・workspace 閉鎖後は残存参照を変更しても発火しない。
    let bgTab = try XCTUnwrap(wc.workspaces[1].tabs.first)
    wc.closeTab(homeTab, origin: .controlAPI)
    wc.closeWorkspace(1, origin: .controlAPI)
    _ = armWait(id: 2, kinds: ["title"], tabId: nil)
    homeTab.surface.title = "after-tab-close"
    bgTab.surface.title = "after-ws-close"
    w.barrier()
  }

  /// 休眠復元タブは `WindowController()` 起動だけで会話名が自動解決され、
  /// 稼働中タブは `controlReportAgent`（`done`）でローカル記録の更新が即時反映される。
  func testRestoredDormantTabResolvesAutomaticallyAndReportAgentRefreshesLiveTab() throws {
    let roots = try XCTUnwrap(AgentSessionTitleReader.rootsOverride)
    try FileManager.default.createDirectory(
      at: roots.agyAnnotationsDir, withIntermediateDirectories: true)
    try Data("title: \"Restored Agy\"\n".utf8).write(
      to: roots.agyAnnotationsDir.appendingPathComponent("ag-r.pbtxt"))
    try Data("{\"id\":\"cx-1\",\"thread_name\":\"Codex Initial\"}\n".utf8).write(
      to: roots.codexSessionIndexURL)

    let wc = try makeBackgroundController(tabs: [
      TabState(
        cwd: "/tmp/proj", agent: AgentSession(command: "agy", sessionId: "ag-r"),
        explicitTitle: nil),
      TabState(cwd: "/tmp/proj", agent: nil, explicitTitle: nil),
    ])
    let dormant = wc.workspaces[1].tabs[0]
    let live = wc.workspaces[1].tabs[1]

    pumpMain(
      until: { dormant.displayTitle(workspaceRoot: "/tmp/proj") == "Restored Agy" },
      "休眠タブが起動復元で自動解決される")
    XCTAssertEqual(try listTabTitle(wc, tabId: dormant.id), "Restored Agy")

    wc.controlReportAgent(
      tab: live, report: AgentHookReport(agent: "codex", state: "working", sessionId: "cx-1"))
    wc.flushChrome()
    pumpMain(
      until: { live.displayTitle(workspaceRoot: "/tmp/proj") == "Codex Initial" },
      "初回 sessionId 確定で解決される")

    let w = armWait(id: 1, kinds: ["title"], tabId: live.id)
    try Data(
      "{\"id\":\"cx-1\",\"thread_name\":\"Codex Initial\"}\n{\"id\":\"cx-1\",\"thread_name\":\"Codex Done\"}\n"
        .utf8
    ).write(to: roots.codexSessionIndexURL, options: .atomic)
    wc.controlReportAgent(
      tab: live, report: AgentHookReport(agent: "codex", state: "done", sessionId: "cx-1"))

    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "Codex Done")
    XCTAssertEqual(try listTabTitle(wc, tabId: live.id), "Codex Done")
  }
}
