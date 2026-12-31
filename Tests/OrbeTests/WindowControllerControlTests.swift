import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WindowControllerControlTests: OrbeTestCase {
  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  func agentTab(_ id: String) -> TabState {
    TabState(
      cwd: "/tmp", agent: AgentSession(command: "unknown", sessionId: id), explicitTitle: nil)
  }

  static let plainTab = TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)

  func tabbed(_ name: String, tabs: [TabState] = [plainTab]) -> WorkspaceState {
    WorkspaceState(name: name, rootPath: "/tmp", activeTab: 0, tabs: tabs)
  }

  func restore(activeWorkspace: Int, _ workspaces: [WorkspaceState]) throws
    -> WindowController
  {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: activeWorkspace,
      workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController()
  }

  func row(_ wc: WindowController, name: String) -> [String: Any]? {
    wc.session.controlListWorkspaces().first { $0["name"] as? String == name }
  }

  func failure<T>(_ result: Result<T, ControlError>) -> ControlError? {
    if case .failure(let error) = result { return error }
    return nil
  }

  func state(_ wc: WindowController) -> [String] {
    wc.workspaces.map { "\($0.name) \($0.rootPath) \($0.tabs.count)" }
  }

  func testActivateAlreadyActiveWorkspaceIsIdempotent() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main"), tabbed("background")])
    let main = try XCTUnwrap(row(wc, name: "main"))
    let mainId = try XCTUnwrap(workspaceUUID(main["id"]))
    let before = try XCTUnwrap(wc.session.controlActivateWorkspace(workspaceId: mainId))

    let again = try XCTUnwrap(
      wc.session.controlActivateWorkspace(workspaceId: mainId), "既アクティブへの activate も success")
    XCTAssertEqual(again.activeWorkspaceId, mainId, "アクティブは移らず自身を返す")
    XCTAssertEqual(again.tabIds, before.tabIds, "冪等: タブ集合は増えも変わりもしない")
    XCTAssertEqual(wc.window.title, "main", "title 不変")
  }

  func testActivateUnknownWorkspaceIdReturnsNilWithoutFallback() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main"), tabbed("background")])
    XCTAssertNil(
      wc.session.controlActivateWorkspace(workspaceId: UUID()), "未知 id はフォールバックせず nil")
    XCTAssertEqual(wc.window.title, "main", "未知 id の activate はアクティブを変えない")
  }

  func testActivateReturnedTabIdsMatchListTabsDerivation() throws {
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main"), tabbed("background", tabs: [Self.plainTab, Self.plainTab])])
    let bgId = try XCTUnwrap(workspaceUUID(row(wc, name: "background")?["id"]))

    let result = try XCTUnwrap(wc.session.controlActivateWorkspace(workspaceId: bgId))
    let fromListTabs = try wc.session.controlListTabs(workspaceId: nil).get()
      .filter { workspaceUUID($0["workspaceId"]) == bgId }
      .compactMap { $0["tabId"] as? Int }
    XCTAssertEqual(result.tabIds.count, 2, "2 タブ分の id を返す")
    XCTAssertEqual(result.tabIds, fromListTabs, "activate の tabIds は list_tabs と同一導出")
  }

  func testActivateEmptyDormantWorkspaceShowsEmptyAndReturnsNoTabs() throws {
    let wc = try restore(
      activeWorkspace: 0,
      [
        tabbed("main"),
        WorkspaceState(name: "empty", rootPath: "/tmp", activeTab: 0, tabs: []),
      ])
    let emptyId = try XCTUnwrap(workspaceUUID(row(wc, name: "empty")?["id"]))

    let result = try XCTUnwrap(wc.session.controlActivateWorkspace(workspaceId: emptyId))
    XCTAssertEqual(result.activeWorkspaceId, emptyId)
    XCTAssertTrue(result.tabIds.isEmpty, "0タブ WS はシェルを起こさず tabIds は空配列")
    XCTAssertEqual(wc.window.title, "empty", "0タブ WS も activate で前面化する")
    let projected = try XCTUnwrap(row(wc, name: "empty"))
    XCTAssertEqual(projected["active"] as? Bool, true)
    XCTAssertEqual(projected["activated"] as? Bool, false, "前面選択と起床済みタブの有無は別軸")
    XCTAssertEqual(projected["dormantAgentCount"] as? Int, 0)
    XCTAssertNotNil(wc.current.lastUsedAt, "0 タブでも、前面に出せば最近使った順が進む")
  }

  func testConfigSetRejectsInvalidScope() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main")])
    let result = wc.session.controlConfigSet(
      key: "font-size", value: 14, scope: "session", workspaceId: nil)
    guard case .failure(let err) = result else { return XCTFail("未知 scope は failure") }
    XCTAssertEqual(err.code, -32602, "invalid scope の invalid params")
  }

  func testRemoveWorkspacePreservesPaletteFilterAndClampsOnlyPastTheLastRow() throws {
    let wc = try restore(
      activeWorkspace: 0, [tabbed("main"), tabbed("api-a"), tabbed("api-b"), tabbed("api-c")])
    let first = wc.workspaces[1].id
    let second = wc.workspaces[2].id
    wc.showWorkspacePalette()
    let render = try XCTUnwrap(wc.model.workspacePalette?.render)
    render.query = "api"
    render.onQueryChange()
    render.onDown()

    _ = try wc.session.controlRemoveWorkspace(workspaceId: first).get()
    XCTAssertEqual(render.query, "api")
    XCTAssertEqual(render.rows.dropLast().map(\.label), ["api-b", "api-c"])
    XCTAssertEqual(render.selected, 1)

    render.onJumpBottom()
    _ = try wc.session.controlRemoveWorkspace(workspaceId: second).get()
    XCTAssertEqual(render.query, "api")
    XCTAssertEqual(render.rows.dropLast().map(\.label), ["api-c"])
    XCTAssertEqual(render.selected, render.rows.count - 1)
  }

  func testRemoveLastRegularWorkspaceIsRejected() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("solo")])
    let id = try XCTUnwrap(workspaceUUID(row(wc, name: "solo")?["id"]))
    guard case .failure(let err) = wc.session.controlRemoveWorkspace(workspaceId: id) else {
      return XCTFail("最後の通常 workspace の削除は failure")
    }
    XCTAssertEqual(err.code, -32000)
    XCTAssertEqual(err.message, "cannot remove the last regular workspace")
    XCTAssertEqual(wc.regularWorkspaces.map(\.name), ["solo"])
  }

  func testHomeRejectsRemoveAndSetRootButAcceptsRename() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main"), tabbed("other")])
    let home = try XCTUnwrap(wc.workspaces.last)
    let root = home.rootPath

    guard case .failure(let removal) = wc.session.controlRemoveWorkspace(workspaceId: home.id)
    else {
      return XCTFail("Home の削除は failure")
    }
    XCTAssertEqual(removal.code, -32000)
    XCTAssertEqual(removal.message, "cannot remove Home")
    guard
      case .failure(let reroot) = wc.session.controlSetWorkspaceRoot(
        workspaceId: home.id, rootPath: "/tmp")
    else { return XCTFail("Home の root 変更は failure") }
    XCTAssertEqual(reroot.code, -32000)
    XCTAssertTrue(wc.workspaces.contains { $0 === home })
    XCTAssertEqual(home.rootPath, root)

    guard case .success = wc.session.controlRenameWorkspace(workspaceId: home.id, name: "notes")
    else {
      return XCTFail("Home の改名は通る")
    }
    XCTAssertEqual(home.name, "notes")
  }

  func testUnknownTargetsAreRejectedWithoutChanges() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main"), tabbed("other")])
    let unknown = UUID()
    let before = state(wc)

    let unknownTargets: KeyValuePairs<String, ControlError?> = [
      "remove_workspace": failure(wc.session.controlRemoveWorkspace(workspaceId: unknown)),
      "rename_workspace": failure(
        wc.session.controlRenameWorkspace(workspaceId: unknown, name: "x")),
      "set_workspace_root": failure(
        wc.session.controlSetWorkspaceRoot(workspaceId: unknown, rootPath: "/")),
      "spawn": failure(
        wc.session.controlSpawn(workspaceId: unknown, cwd: nil, command: nil, openedByJob: false)),
      "close_tab": failure(wc.session.controlCloseTab(tabId: 999_999)),
      "focus_tab": failure(wc.session.controlFocusTab(tabId: 999_999)),
      "config_list": failure(wc.session.controlConfigList(workspaceId: unknown)),
      "config_set": failure(
        wc.session.controlConfigSet(
          key: "font-size", value: 20, scope: "workspace", workspaceId: unknown)),
    ]
    for (operation, error) in unknownTargets { XCTAssertEqual(error?.code, -32004, operation) }

    XCTAssertEqual(state(wc), before, "workspace の名前・root・数とタブの枚数は変わらない")
  }

  private func pathOperations(of session: SessionController, workspaceId main: UUID)
    -> KeyValuePairs<String, (key: String, run: (String) -> ControlError?)>
  {
    [
      "spawn": (
        "cwd",
        {
          self.failure(
            session.controlSpawn(workspaceId: nil, cwd: $0, command: nil, openedByJob: false))
        }
      ),
      "spawn_agent": (
        "cwd",
        {
          self.failure(
            session.controlSpawnAgent(
              command: "codex", workspaceId: nil, cwd: $0, prompt: nil, openedByJob: false))
        }
      ),
      "resume_agent": (
        "cwd",
        {
          self.failure(
            session.controlResumeAgent(
              command: "codex", sessionId: "s-1", workspaceId: nil, cwd: $0, openedByJob: false))
        }
      ),
      "set_workspace_root": (
        "rootPath",
        { self.failure(session.controlSetWorkspaceRoot(workspaceId: main, rootPath: $0)) }
      ),
      "create_workspace": (
        "rootPath",
        {
          self.failure(
            session.controlCreateWorkspace(name: "new", rootPath: $0, openedByJob: false))
        }
      ),
    ]
  }

  func testPathsThatAreNotExistingFoldersAreRejectedWithoutChanges() throws {
    var agentInstalled = SettingsLayer()
    agentInstalled[SettingKeys.agentCommandCodex] = "my-codex"
    let wc = try restore(
      activeWorkspace: 0,
      [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0, tabs: [Self.plainTab],
          settingsOverride: agentInstalled)
      ])
    let main = wc.current.id
    let folder = TestScratch.caseDir.path
    let missing = folder + "/missing"
    let file = folder + "/file"
    try "".write(toFile: file, atomically: true, encoding: .utf8)

    for (operation, (key, run)) in pathOperations(of: wc.session, workspaceId: main) {
      let before = state(wc)
      for path in [missing, file] {
        let error = run(path)
        XCTAssertEqual(error?.code, -32602, operation)
        XCTAssertEqual(
          error?.message, "invalid \(key): not an existing directory: \(path)", operation)
      }
      XCTAssertEqual(state(wc), before, "\(operation): 拒否したら何も変えない")

      XCTAssertNil(run(folder), "\(operation): 実在するフォルダなら通る")
      XCTAssertNotEqual(state(wc), before, "\(operation): 通った操作の結果は、呼び出しが戻った時点で見える")
    }
  }

  func testCreateWorkspaceWithoutRootPathUsesHome() throws {
    let wc = try restore(
      activeWorkspace: 0,
      [
        WorkspaceState(
          name: "main", rootPath: "/private/tmp/ws-root", activeTab: 0,
          tabs: [TabState(cwd: "/private/tmp", agent: nil, explicitTitle: nil)])
      ])
    XCTAssertEqual(wc.activeTab?.cwd, "/private/tmp", "前提: アクティブタブの cwd はホームと別")
    guard
      case .success(let value) = wc.session.controlCreateWorkspace(
        name: "proj", rootPath: nil, openedByJob: false)
    else {
      return XCTFail("rootPath 省略の作成は success")
    }
    XCTAssertEqual(
      (value as? [String: Any])?["rootPath"] as? String, NSHomeDirectory(),
      "省略時の root はホーム（アクティブタブの cwd でも作成元 workspace の rootPath でもない）")
  }

  func testSpawnWithoutCwdIntoInactiveWorkspaceUsesItsRootPath() throws {
    let wc = try restore(
      activeWorkspace: 0,
      [
        tabbed("main"),
        WorkspaceState(name: "bg", rootPath: "/tmp/bg-root", activeTab: 0, tabs: []),
      ])
    let bgId = try XCTUnwrap(workspaceUUID(row(wc, name: "bg")?["id"]))
    let tabId = try wc.session.controlSpawn(
      workspaceId: bgId, cwd: nil, command: nil, openedByJob: false
    )
    .get()
    let tab = try wc.session.controlListTabs(workspaceId: nil).get().first {
      $0["tabId"] as? Int == tabId
    }
    XCTAssertEqual(
      tab?["cwd"] as? String, "/tmp/bg-root", "対象（背景）WS の rootPath で開く")
    XCTAssertEqual(wc.window.title, "main", "アクティブ WS は変わらない")
  }
}
