import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WindowControllerTabControlTests: OrbeTestCase {
  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  private static let plainTab = TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)

  private func tabbed(_ name: String, tabs: [TabState] = [plainTab]) -> WorkspaceState {
    WorkspaceState(name: name, rootPath: "/tmp", activeTab: 0, tabs: tabs)
  }

  private func twoTabbed(_ name: String) -> WorkspaceState {
    tabbed(name, tabs: [Self.plainTab, Self.plainTab])
  }

  private func agentTab(_ id: String) -> TabState {
    TabState(
      cwd: "/tmp", agent: AgentSession(command: "unknown", sessionId: id), explicitTitle: nil)
  }

  private func restore(activeWorkspace: Int, _ workspaces: [WorkspaceState]) throws
    -> WindowController
  {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: activeWorkspace,
      workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController()
  }

  private func row(_ wc: WindowController, name: String) -> [String: Any]? {
    wc.session.controlListWorkspaces().first { $0["name"] as? String == name }
  }

  func testCreatedWorkspaceFirstTabOpensAtRootPath() throws {
    let expected = ("~/orbe-create-test" as NSString).expandingTildeInPath
    let wc = try restore(activeWorkspace: 0, [tabbed("default")])
    wc.session.createWorkspace(name: "infra", rootPath: "~/orbe-create-test")
    XCTAssertEqual(wc.current.name, "infra", "作成した WS がアクティブ")
    XCTAssertEqual(wc.current.rootPath, expected, "rootPath は ~ 展開して保存")
    XCTAssertEqual(wc.current.tabs.count, 1, "0タブから初回シェル 1 枚")
    XCTAssertEqual(wc.current.tabs.first?.cwd, expected, "初回タブの cwd は rootPath（ホームでない）")
  }

  func testClosingLiveTabInForegroundMixedWorkspaceMaterializesRemainingTab() throws {
    let wc = try restore(
      activeWorkspace: 0, [tabbed("mixed", tabs: [Self.plainTab, agentTab("sleeping")])])
    XCTAssertTrue(wc.current.tabs[0].activated, "選択タブは同期で起床")
    XCTAssertFalse(wc.current.tabs[1].activated, "main queue に戻る前の hidden タブは休眠")
    XCTAssertEqual(wc.current.dormantAgentCount(), 1)
    let stamp = Date(timeIntervalSinceReferenceDate: 1)
    wc.current.lastUsedAt = stamp

    wc.session.closeTab(wc.current.tabs[0], origin: .controlAPI)

    XCTAssertEqual(wc.current.tabs.count, 1)
    XCTAssertTrue(wc.current.tabs[0].activated, "描き直しで残存タブは同期 materialize")
    XCTAssertTrue(wc.current.activated)
    XCTAssertEqual(wc.current.dormantAgentCount(), 0)
    XCTAssertEqual(wc.current.lastUsedAt, stamp, "閉鎖の後の描き直しは MRU を動かさない")
  }

  func testCloseTabByIdRemovesTab() throws {
    let wc = try restore(activeWorkspace: 0, [twoTabbed("main")])
    let tabIds = Set(
      try wc.session.controlListTabs(workspaceId: nil).get().compactMap { $0["tabId"] as? Int })
    XCTAssertEqual(tabIds.count, 2, "前提: 2 タブ")
    let victim = try XCTUnwrap(tabIds.first)
    let victimTab = try XCTUnwrap(wc.current.tabs.first { $0.id == victim })
    setReportedState(victimTab, "idle", sessionId: "live-1")
    guard case .success = wc.session.controlCloseTab(tabId: victim) else {
      return XCTFail("close_tab は success")
    }
    XCTAssertFalse(
      try wc.session.controlListTabs(workspaceId: nil).get().contains {
        $0["tabId"] as? Int == victim
      },
      "閉じたタブは消える")
    XCTAssertEqual(
      wc.sessionLog.lastEvent(sessionId: "live-1")?.closeOrigin, .controlAPI,
      "制御 API の閉鎖は同一性の終わり方 controlAPI としてログに写る")
  }

  func testFocusTabAcrossWorkspacesActivatesTarget() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main"), tabbed("background")])
    XCTAssertEqual(wc.window.title, "main", "前提: main がアクティブ")
    let main = try XCTUnwrap(wc.activeTab)
    let terminal = try XCTUnwrap(wc.surfaceView(of: main))
    terminal.showSearch()
    let searchBar = try XCTUnwrap(terminal.searchBar)
    pumpMain(until: { wc.window.firstResponder is NSTextView }, "前提: main の検索欄にフォーカス")
    let bgId = try XCTUnwrap(workspaceUUID(row(wc, name: "background")?["id"]))
    let bgTab = try XCTUnwrap(
      try wc.session.controlListTabs(workspaceId: nil).get().first {
        workspaceUUID($0["workspaceId"]) == bgId
      }?["tabId"] as? Int)
    guard case .success = wc.session.controlFocusTab(tabId: bgTab) else {
      return XCTFail("focus_tab は success")
    }
    XCTAssertEqual(wc.window.title, "background", "別 WS のタブ focus は当該 WS を activate する")
    XCTAssertTrue(
      wc.window.firstResponder === wc.activeTab.flatMap { wc.surfaceView(of: $0) },
      "first responder はそのタブの surface へ移る")

    wc.showWorkspacePalette()
    pumpMain(until: { wc.window.firstResponder is NSTextView }, "前提: パレットの入力欄にフォーカス")
    guard case .success = wc.session.controlFocusTab(tabId: main.id) else {
      return XCTFail("focus_tab は success")
    }
    XCTAssertTrue(wc.activeTab === main, "パレットが開いていても選択は移る")
    XCTAssertTrue(
      holds(for: 0.3) {
        (wc.window.firstResponder as? NSView)?.isDescendant(of: searchBar) == false
      }, "検索欄はフォーカスを取らない")
    insertText("a", into: wc.window)
    XCTAssertEqual(wc.model.workspacePalette?.render.query, "a", "文字はパレットに入る")
    XCTAssertEqual(
      MainActor.assumeIsolated { searchBar.rootView.model.needle }, "", "文字は検索欄に入らない")

    wc.dismissPalette()
    XCTAssertTrue(wc.window.firstResponder === terminal, "パレットを閉じると、フォーカスは選択が移った先の端末へ移る")
  }

  func testListTabsMarksTheSelectedTabOfEveryWorkspaceActive() throws {
    let wc = try restore(
      activeWorkspace: 0,
      [
        twoTabbed("main"),
        WorkspaceState(
          name: "background", rootPath: "/tmp", activeTab: 1,
          tabs: [Self.plainTab, Self.plainTab]),
      ])
    let background = try XCTUnwrap(wc.workspaces.first { $0.name == "background" })
    XCTAssertEqual(wc.store.screen.selectedTabIndex(in: background), 1, "前提: 背景 WS は 2 枚目を選択中")
    guard case .success = wc.session.controlFocusTab(tabId: wc.current.tabs[1].id) else {
      return XCTFail("focus_tab は success")
    }

    let active = try wc.session.controlListTabs(workspaceId: nil).get().filter {
      $0["active"] as? Bool == true
    }

    XCTAssertEqual(
      Set(active.compactMap { $0["tabId"] as? Int }),
      [wc.current.tabs[1].id, background.tabs[1].id],
      "前面・背景それぞれの選択中タブが 1 枚ずつ true")
  }

  private func armTabClosedWait(_ wire: ControlWire, id: Int, tabId: Int) {
    wire.send([
      "jsonrpc": "2.0", "id": id, "method": "wait_for_event",
      "params": ["kinds": ["tab_closed"], "tabId": tabId],
    ])
    wire.barrier()
  }

  private func closedTabId(_ response: [String: Any]?) -> Int? {
    ((response?["result"] as? [String: Any])?["event"] as? [String: Any])?["tabId"] as? Int
  }

  func testCloseTabEmitsTabClosedForTheClosedForegroundTab() throws {
    let wc = try restore(activeWorkspace: 0, [twoTabbed("main")])
    let victim = wc.current.tabs[0].id
    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    armTabClosedWait(wire, id: 1, tabId: victim)

    guard case .success = wc.session.controlCloseTab(tabId: victim) else {
      return XCTFail("close_tab は success")
    }

    XCTAssertEqual(closedTabId(wire.nextResponse()), victim, "閉じたタブの id で tab_closed が流れる")
  }

  func testCloseWorkspaceEmitsTabClosedForEveryTabItHeld() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main"), twoTabbed("doomed")])
    let doomed = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "doomed" })
    let held = wc.workspaces[doomed].tabs.map(\.id)
    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    for (i, tabId) in held.enumerated() { armTabClosedWait(wire, id: i + 1, tabId: tabId) }

    wc.closeWorkspace(doomed)

    XCTAssertEqual(
      Set([closedTabId(wire.nextResponse()), closedTabId(wire.nextResponse())].compactMap { $0 }),
      Set(held), "閉じた workspace の全タブが tab_closed を流す")
  }

  func testConfigSetGlobalWithAWorkspaceIdIsRefused() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main")])
    let main = try XCTUnwrap(workspaceUUID(row(wc, name: "main")?["id"]))
    guard
      case .failure(let error) = wc.session.controlConfigSet(
        key: "font-size", value: 21, scope: "global", workspaceId: main)
    else { return XCTFail("global に workspaceId を添えた config_set が通った") }
    XCTAssertEqual(error.code, -32602)
    XCTAssertEqual(error.message, "invalid workspaceId: scope global takes no workspaceId")
    XCTAssertNil(wc.settingsStore.global[SettingKeys.fontSize], "global の層は変わらない")
  }

  func testListTabsNarrowsToTheNamedWorkspace() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main"), tabbed("background")])
    let bgId = try XCTUnwrap(workspaceUUID(row(wc, name: "background")?["id"]))

    let rows = try wc.session.controlListTabs(workspaceId: bgId).get()

    XCTAssertEqual(rows.count, 1)
    XCTAssertEqual(rows.first.flatMap { workspaceUUID($0["workspaceId"]) }, bgId)
    guard case .failure(let error) = wc.session.controlListTabs(workspaceId: UUID()) else {
      return XCTFail("未知 id の list_tabs が通った")
    }
    XCTAssertEqual(error.code, -32004)
  }
}
