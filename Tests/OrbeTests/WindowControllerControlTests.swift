import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// workspace を操作する制御 API の、`ControlTarget` 適合の観測可能な契約を固定する。
/// 対象は `activate_workspace` の実体 `controlActivateWorkspace`、root の既定、`spawn` の cwd、拒否する操作の
/// エラーコード。
///
/// 重要: WindowControllerWorkspaceTests と同様、実 NSWindow に SurfaceView を接続するため
/// **libghostty ランタイムを起動する**（GhosttyKit 必須）。ヘッドレスな純ロジック検証ではない。
///
/// workspace の id は外の口から見える値を確かめるため、`controlListWorkspaces()` の戻りから読む（配列インデックスでなく id で
/// 指す契約でもある）。
///
/// 休眠 workspace が list_workspaces / list_tabs にどう写るかは分割した拡張ファイル
/// `+DormantProjection` が測る。ハーネス（`restore` / `tabbed` / `agentTab` / `row`）は本体が持つ。
final class WindowControllerControlTests: OrbeTestCase {
  override func setUp() {
    super.setUp()
    // 言語確定済み（returning user）として起動し、初回言語選択 overlay を出さない（overlay は焦点を渡さない）。
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  // MARK: - fixtures / helpers

  /// resume 未対応 agent を載せたタブ（消費時に素シェル化するが休眠チケットには数える）。
  func agentTab(_ id: String) -> TabState {
    TabState(
      cwd: "/tmp", agent: AgentSession(command: "unknown", sessionId: id), explicitTitle: nil)
  }

  static let plainTab = TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)

  /// 素のシェルタブ 1 枚（既定）または指定タブ群を持つ workspace 状態。
  func tabbed(_ name: String, tabs: [TabState] = [plainTab]) -> WorkspaceState {
    WorkspaceState(name: name, rootPath: "/tmp", activeTab: 0, tabs: tabs)
  }

  /// ディスクへ workspaces を書いてから復元済み WindowController を返す。
  func restore(activeWorkspace: Int, _ workspaces: [WorkspaceState]) throws
    -> WindowController
  {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: activeWorkspace,
      workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController()
  }

  /// controlListWorkspaces から (name==) の行を引く。
  func row(_ wc: WindowController, name: String) -> [String: Any]? {
    wc.controlListWorkspaces().first { $0["name"] as? String == name }
  }

  /// 拒否された操作のエラー。通った操作は nil。
  func failure<T>(_ result: Result<T, ControlError>) -> ControlError? {
    if case .failure(let error) = result { return error }
    return nil
  }

  /// 操作が変えうるもの。workspace の名前・root・数と、タブの枚数。
  func state(_ wc: WindowController) -> [String] {
    wc.workspaces.map { "\($0.name) \($0.rootPath) \($0.tabs.count)" }
  }

  // MARK: - controlActivateWorkspace

  /// 既にアクティブな workspace への activate は no-op で成功する（冪等）——切替も採番も起きず、
  /// 自身の id を返し title は変わらない。
  func testActivateAlreadyActiveWorkspaceIsIdempotent() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main"), tabbed("background")])
    let main = try XCTUnwrap(row(wc, name: "main"))
    let mainId = try XCTUnwrap(workspaceUUID(main["id"]))
    let before = try XCTUnwrap(wc.controlActivateWorkspace(workspaceId: mainId))

    let again = try XCTUnwrap(
      wc.controlActivateWorkspace(workspaceId: mainId), "既アクティブへの activate も success")
    XCTAssertEqual(again.activeWorkspaceId, mainId, "アクティブは移らず自身を返す")
    XCTAssertEqual(again.tabIds, before.tabIds, "冪等: タブ集合は増えも変わりもしない")
    XCTAssertEqual(wc.window.title, "main", "title 不変")
  }

  /// 未知の workspaceId は nil（アクティブへフォールバックしない）——ここが
  /// dispatch 側で `-32004 workspace not found` に畳まれる継ぎ目。アクティブは変わらない。
  func testActivateUnknownWorkspaceIdReturnsNilWithoutFallback() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main"), tabbed("background")])
    XCTAssertNil(
      wc.controlActivateWorkspace(workspaceId: UUID()), "未知 id はフォールバックせず nil")
    XCTAssertEqual(wc.window.title, "main", "未知 id の activate はアクティブを変えない")
  }

  /// 返す tabIds は `list_tabs`（controlListTabs）の当該 workspace 導出と一致する
  /// （activate 応答と後続 list_tabs がズレない契約）。
  func testActivateReturnedTabIdsMatchListTabsDerivation() throws {
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main"), tabbed("background", tabs: [Self.plainTab, Self.plainTab])])
    let bgId = try XCTUnwrap(workspaceUUID(row(wc, name: "background")?["id"]))

    let result = try XCTUnwrap(wc.controlActivateWorkspace(workspaceId: bgId))
    let fromListTabs = try wc.controlListTabs(workspaceId: nil).get()
      .filter { workspaceUUID($0["workspaceId"]) == bgId }
      .compactMap { $0["tabId"] as? Int }
    XCTAssertEqual(result.tabIds.count, 2, "2 タブ分の id を返す")
    XCTAssertEqual(result.tabIds, fromListTabs, "activate の tabIds は list_tabs と同一導出")
  }

  /// 0タブの休眠 workspace を activate すると、前面化はするがシェルは自動起動せず、
  /// tabIds は空配列で返る（0タブ空状態の表示・自動起こしなしの契約）。
  func testActivateEmptyDormantWorkspaceShowsEmptyAndReturnsNoTabs() throws {
    let wc = try restore(
      activeWorkspace: 0,
      [
        tabbed("main"),
        WorkspaceState(name: "empty", rootPath: "/tmp", activeTab: 0, tabs: []),  // 0タブ休眠
      ])
    let emptyId = try XCTUnwrap(workspaceUUID(row(wc, name: "empty")?["id"]))

    let result = try XCTUnwrap(wc.controlActivateWorkspace(workspaceId: emptyId))
    XCTAssertEqual(result.activeWorkspaceId, emptyId)
    XCTAssertTrue(result.tabIds.isEmpty, "0タブ WS はシェルを起こさず tabIds は空配列")
    XCTAssertEqual(wc.window.title, "empty", "0タブ WS も activate で前面化する")
    let projected = try XCTUnwrap(row(wc, name: "empty"))
    XCTAssertEqual(projected["active"] as? Bool, true)
    XCTAssertEqual(projected["activated"] as? Bool, false, "前面選択と起床済みタブの有無は別軸")
    XCTAssertEqual(projected["dormantAgentCount"] as? Int, 0)
    XCTAssertNotNil(wc.current.lastUsedAt, "0 タブでも、前面に出せば最近使った順が進む")
  }

  // MARK: - 拒否する操作（エラーコードを返し、何も変えない）

  /// config_set は未知 scope を -32602 で弾く（global/workspace 以外は受け付けない）。
  func testConfigSetRejectsInvalidScope() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main")])
    let result = wc.controlConfigSet(
      key: "font-size", value: 14, scope: "session", workspaceId: nil)
    guard case .failure(let err) = result else { return XCTFail("未知 scope は failure") }
    XCTAssertEqual(err.code, -32602, "invalid scope の invalid params")
  }

  /// remove_workspace は最後の通常 workspace を -32000 で弾く（closeWorkspace の no-op を CLI へ明示エラー化）。
  /// Home が残っていても数に入れない。
  func testRemoveLastRegularWorkspaceIsRejected() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("solo")])
    let id = try XCTUnwrap(workspaceUUID(row(wc, name: "solo")?["id"]))
    guard case .failure(let err) = wc.controlRemoveWorkspace(workspaceId: id) else {
      return XCTFail("最後の通常 workspace の削除は failure")
    }
    XCTAssertEqual(err.code, -32000)
    XCTAssertEqual(err.message, "cannot remove the last regular workspace")
    XCTAssertEqual(wc.regularWorkspaces.map(\.name), ["solo"])
  }

  /// Home は remove_workspace も set_workspace_root も -32000 で弾き、一覧も root も変えない。改名は通る。
  func testHomeRejectsRemoveAndSetRootButAcceptsRename() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main"), tabbed("other")])
    let home = try XCTUnwrap(wc.workspaces.last)
    let root = home.rootPath

    guard case .failure(let removal) = wc.controlRemoveWorkspace(workspaceId: home.id) else {
      return XCTFail("Home の削除は failure")
    }
    XCTAssertEqual(removal.code, -32000)
    XCTAssertEqual(removal.message, "cannot remove Home")
    guard
      case .failure(let reroot) = wc.controlSetWorkspaceRoot(workspaceId: home.id, rootPath: "/tmp")
    else { return XCTFail("Home の root 変更は failure") }
    XCTAssertEqual(reroot.code, -32000)
    XCTAssertTrue(wc.workspaces.contains { $0 === home })
    XCTAssertEqual(home.rootPath, root)

    guard case .success = wc.controlRenameWorkspace(workspaceId: home.id, name: "notes") else {
      return XCTFail("Home の改名は通る")
    }
    XCTAssertEqual(home.name, "notes")
  }

  /// 未知の workspace・タブへの操作は -32004 で拒否し、何も変えない。
  ///
  /// 未知の workspace への spawn を通すと、アクティブな workspace へ黙ってタブが開く。
  func testUnknownTargetsAreRejectedWithoutChanges() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main"), tabbed("other")])
    let unknown = UUID()
    let before = state(wc)

    let unknownTargets: KeyValuePairs<String, ControlError?> = [
      "remove_workspace": failure(wc.controlRemoveWorkspace(workspaceId: unknown)),
      "rename_workspace": failure(wc.controlRenameWorkspace(workspaceId: unknown, name: "x")),
      "set_workspace_root": failure(
        wc.controlSetWorkspaceRoot(workspaceId: unknown, rootPath: "/tmp")),
      "spawn": failure(wc.controlSpawn(workspaceId: unknown, cwd: nil, command: nil)),
      "close_tab": failure(wc.controlCloseTab(tabId: 999_999)),
      "focus_tab": failure(wc.controlFocusTab(tabId: 999_999)),
      "config_list": failure(wc.controlConfigList(workspaceId: unknown)),
      "config_set": failure(
        wc.controlConfigSet(key: "font-size", value: 20, scope: "workspace", workspaceId: unknown)),
    ]
    for (operation, error) in unknownTargets { XCTAssertEqual(error?.code, -32004, operation) }

    XCTAssertEqual(state(wc), before, "workspace の名前・root・数とタブの枚数は変わらない")
  }

  /// `cwd` と `rootPath` に、ファイルか実在しないパスを渡した操作は、どれも -32602 で拒否し、何も変えない。
  ///
  /// 壊れると何が起きるか: 打ち間違えたパスでも成功が返り、タブやエージェントが、指定と違うフォルダで動く。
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

    let operations: KeyValuePairs<String, (key: String, run: (String) -> ControlError?)> = [
      "spawn": (
        "cwd", { self.failure(wc.controlSpawn(workspaceId: nil, cwd: $0, command: nil)) }
      ),
      "spawn_agent": (
        "cwd",
        {
          self.failure(
            wc.controlSpawnAgent(command: "codex", workspaceId: nil, cwd: $0, prompt: nil))
        }
      ),
      "resume_agent": (
        "cwd",
        {
          self.failure(
            wc.controlResumeAgent(command: "codex", sessionId: "s-1", workspaceId: nil, cwd: $0))
        }
      ),
      "set_workspace_root": (
        "rootPath", { self.failure(wc.controlSetWorkspaceRoot(workspaceId: main, rootPath: $0)) }
      ),
      "create_workspace": (
        "rootPath", { self.failure(wc.controlCreateWorkspace(name: "new", rootPath: $0)) }
      ),
    ]
    for (operation, (key, run)) in operations {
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

  // MARK: - controlCreateWorkspace の root の既定（create_workspace）

  /// rootPath を省略した create_workspace は、アクティブタブの cwd に関わらずホームを root にして作る。
  ///
  /// 壊れると何が起きるか: root を指定せず作った workspace が今いる既存 workspace の中に紐づき、そこで
  /// 開くタブもエージェントも別ディレクトリで走る。省略時の既定は API 側の契約なので、GUI の作成フォーム
  /// （root を必ず渡す）を直しても静かに割れる。
  func testCreateWorkspaceWithoutRootPathUsesHome() throws {
    let wc = try restore(
      activeWorkspace: 0,
      [
        WorkspaceState(
          name: "main", rootPath: "/private/tmp/ws-root", activeTab: 0,
          tabs: [TabState(cwd: "/private/tmp", agent: nil, explicitTitle: nil)])
      ])
    XCTAssertEqual(wc.activeTab?.cwd, "/private/tmp", "前提: アクティブタブの cwd はホームと別")
    guard case .success(let value) = wc.controlCreateWorkspace(name: "proj", rootPath: nil) else {
      return XCTFail("rootPath 省略の作成は success")
    }
    XCTAssertEqual(
      (value as? [String: Any])?["rootPath"] as? String, NSHomeDirectory(),
      "省略時の root はホーム（アクティブタブの cwd でも作成元 workspace の rootPath でもない）")
  }

  // MARK: - controlSpawn の cwd フォールバック（spawn）

  /// cwd 省略で非アクティブ workspace へ spawn しても、アクティブ側でなく**対象 workspace の**
  /// rootPath へフォールバックする（フォールバック解決は対象 workspace 基準の契約）。
  func testSpawnWithoutCwdIntoInactiveWorkspaceUsesItsRootPath() throws {
    let wc = try restore(
      activeWorkspace: 0,
      [
        tabbed("main"),  // rootPath "/tmp" のアクティブ WS
        WorkspaceState(name: "bg", rootPath: "/tmp/bg-root", activeTab: 0, tabs: []),
      ])
    let bgId = try XCTUnwrap(workspaceUUID(row(wc, name: "bg")?["id"]))
    let tabId = try wc.controlSpawn(workspaceId: bgId, cwd: nil, command: nil).get()
    let tab = try wc.controlListTabs(workspaceId: nil).get().first { $0["tabId"] as? Int == tabId }
    XCTAssertEqual(
      tab?["cwd"] as? String, "/tmp/bg-root", "対象（背景）WS の rootPath で開く")
    XCTAssertEqual(wc.window.title, "main", "アクティブ WS は変わらない")
  }
}
