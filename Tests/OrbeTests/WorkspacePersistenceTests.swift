import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe

final class WorkspacePersistenceTests: OrbeTestCase {

  private let noResume: WorkspaceTab.ResumeSpawn = { _ in nil }

  func testSaveThenLoadFileRoundTrip() throws {
    let tmp = try workspacesFile()
    let original = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 1,
      workspaces: [
        WorkspaceState(
          name: "default", rootPath: "/Users/me", activeTab: 0,
          tabs: [TabState(cwd: "/Users/me/a", agent: nil, explicitTitle: "ed")]),
        WorkspaceState(
          name: "api", rootPath: "/srv/api", activeTab: 1,
          tabs: [
            TabState(cwd: "/srv/api", agent: nil, explicitTitle: nil),
            TabState(cwd: "/srv/api/x", agent: nil, explicitTitle: nil),
          ]),
      ])
    WorkspacePersistence.save(original)

    XCTAssertTrue(FileManager.default.fileExists(atPath: tmp.path), "save で実ファイルが生成される")
    let reloaded = WorkspacePersistence.load()
    XCTAssertEqual(
      reloaded, original, "ディスク経由で名前・rootPath・activeTab・cwd・activeWorkspace が一致")
  }

  func testRestoreAgentTabResolvesResumeAndPreservesAgent() {
    var captured: AgentSession?
    let state = TabState(
      cwd: "/w", agent: AgentSession(command: "claude", sessionId: "abc-123"), explicitTitle: nil)
    let tab = WorkspaceTab.alone(
      restoring: state,
      resumeSpawn: { session in
        captured = session
        return ("claude --resume abc-123", ["PATH": "/usr/bin"])
      })
    XCTAssertNil(captured, "resume 解決は復元時ではなく消費時")
    XCTAssertEqual(tab.tabState(), state, "休眠のままの tabState も agent セッションを保つ")

    tab.recordMaterializationStarted()
    XCTAssertEqual(
      captured, AgentSession(command: "claude", sessionId: "abc-123"),
      "消費時に resumeSpawn へ解決を依頼する")
    XCTAssertEqual(tab.surface!.initialCommand, "claude --resume abc-123", "解決した起動指示が spawn に効く")
    XCTAssertEqual(tab.surface!.initialEnv["PATH"], "/usr/bin")
    XCTAssertEqual(tab.surface!.initialEnv["ORBE_TAB"], String(tab.id), "runtime 契約の env も乗る")
    XCTAssertEqual(tab.tabState(), state, "消費後の tabState も agent セッションを保つ（冪等）")
  }

  func testRestoreAgentTabFallsBackToShellWhenUnresolved() {
    let state = TabState(
      cwd: "/w", agent: AgentSession(command: "unknown", sessionId: "x"), explicitTitle: nil)
    let tab = WorkspaceTab.alone(restoring: state, resumeSpawn: noResume)
    XCTAssertEqual(tab.tabState(), state, "休眠のあいだセッション記録は保持される")

    tab.recordMaterializationStarted()
    XCTAssertEqual(tab.terminalBody!.agentSlot, .none, "解決不可なら消費で素のシェルへ落ちる")
    XCTAssertNil(tab.surface!.initialCommand)
    XCTAssertEqual(
      tab.tabState(), TabState(cwd: "/w", agent: nil, explicitTitle: nil),
      "素シェル化後の tabState に agent は付かない")
  }

  func testAgentWithoutSessionIdKeyLoadsAsNilIdentity() throws {
    let tmp = try workspacesFile()
    let json = """
      {"version":\(WorkspacePersistence.version),"activeWorkspace":0,"workspaces":[\
      {"name":"default","rootPath":"/r","activeTab":0,"tabs":[\
      {"kind":"terminal","cwd":"/r/a","agent":{"command":"claude"}}]}]}
      """
    try Data(json.utf8).write(to: tmp)

    let loaded = try XCTUnwrap(WorkspacePersistence.load(), "sessionId キー欠落で全構成を失わない")
    XCTAssertEqual(
      loaded.workspaces[0].tabs[0],
      TabState(
        cwd: "/r/a", agent: AgentSession(command: "claude", sessionId: nil), explicitTitle: nil),
      "欠落キーは nil として読む（CLI 名の記録は残る）")
    XCTAssertTrue(FileManager.default.fileExists(atPath: tmp.path), "原本を quarantine へ退避しない")
  }

  func testUnsafeSessionIdInWorkspacesJsonNormalizesToPlainShellWithoutQuarantine() throws {
    let tmp = try workspacesFile()
    let json = """
      {"version":\(WorkspacePersistence.version),"activeWorkspace":0,"workspaces":[\
      {"name":"main","rootPath":"/r","activeTab":0,"tabs":[\
      {"kind":"terminal","cwd":"/r/a","agent":{"command":"agy","sessionId":"--dangerously-skip-permissions"}},\
      {"kind":"terminal","cwd":"/r/b","agent":{"command":"claude","sessionId":"valid-1"}}]},\
      {"name":"other","rootPath":"/o","activeTab":0,"tabs":[]}]}
      """
    try Data(json.utf8).write(to: tmp)

    let loaded = try XCTUnwrap(WorkspacePersistence.load(), "不正 sessionId 1 件で全構成を退避しない")
    XCTAssertTrue(FileManager.default.fileExists(atPath: tmp.path), "原本は退避されない")
    XCTAssertEqual(loaded.workspaces.count, 2, "他 workspace も保持される")
    XCTAssertEqual(
      loaded.workspaces[0].tabs[0],
      TabState(cwd: "/r/a", agent: AgentSession(command: "agy", sessionId: nil), explicitTitle: nil)
    )
    XCTAssertEqual(
      loaded.workspaces[0].tabs[1],
      TabState(
        cwd: "/r/b", agent: AgentSession(command: "claude", sessionId: "valid-1"),
        explicitTitle: nil))

    var spawnCalled = false
    var transitions: [WorkspaceTab.IdentityTransition] = []
    let plain = WorkspaceTab.alone(
      restoring: loaded.workspaces[0].tabs[0],
      resumeSpawn: { _ in
        spawnCalled = true
        return ("agy --conversation bad", [:])
      })
    plain.terminalBody!.onIdentityTransition = { transitions.append($0) }
    XCTAssertEqual(plain.terminalBody!.agentSlot, .none, "sessionId 無しの復元タブは最初から素のシェル")
    XCTAssertFalse(plain.isDormantAgent, "休眠エージェント数に含めない")
    XCTAssertNil(plain.tabState().agent, "次回保存で不正記録を落とす")

    plain.recordMaterializationStarted()
    XCTAssertFalse(spawnCalled, "resumeSpawn を呼ばない")
    XCTAssertNil(plain.surface!.initialCommand, "素のシェルとして起動する")
    XCTAssertTrue(transitions.isEmpty, "unresolved を寿命ログへ記録しない")
  }

  func testTabStateDropsIdentitiesWithoutASessionId() {
    let dormant = WorkspaceTab.alone(
      restoring: TabState(
        cwd: "/w", agent: AgentSession(command: "claude", sessionId: nil), explicitTitle: nil),
      resumeSpawn: noResume)
    XCTAssertNil(dormant.tabState().agent, "sessionId 欠落のチケットは保存しない")

    let live = WorkspaceTab.alone(cwd: "/tmp")
    setReportedState(live, "working", command: "claude")
    XCTAssertEqual(
      live.terminalBody!.agentSlot.session, AgentSession(command: "claude", sessionId: nil),
      "前提: 報告が sessionId を運ぶ前の稼働")
    XCTAssertNil(live.tabState().agent, "同一性が未確定の稼働も保存しない")
  }

  func testLegacyV2FileLoadsFlattened() throws {
    let tmp = try workspacesFile()
    let v2 = """
      {"version":2,"activeWorkspace":0,"workspaces":[\
      {"name":"default","rootPath":"/r","activeTab":0,"tabs":[{"leaf":{"cwd":"/r/a"}}]}]}
      """
    try Data(v2.utf8).write(to: tmp)

    let loaded = try XCTUnwrap(WorkspacePersistence.load(), "v2 も load が受理する")
    XCTAssertEqual(loaded.version, WorkspacePersistence.version, "読み込み時点で現行形式へ写す")
    XCTAssertEqual(
      loaded.workspaces[0].tabs, [TabState(cwd: "/r/a", agent: nil, explicitTitle: nil)],
      "既存タブ構成（cwd）を失わず、旧 v2 タブは explicitTitle=nil")
  }

  func testLegacyV3SplitTreeFlattensLeavesInDepthFirstOrder() throws {
    let tmp = try workspacesFile()
    let v3 = """
      {"version":3,"activeWorkspace":0,"workspaces":[\
      {"name":"default","rootPath":"/r","activeTab":1,"tabs":[\
      {"tree":{"leaf":{"cwd":"/a"}},"explicitTitle":"first"},\
      {"tree":{"split":{"vertical":true,"ratio":0.4,\
      "first":{"leaf":{"cwd":"/b"}},\
      "second":{"split":{"vertical":false,"ratio":0.5,\
      "first":{"leaf":{"cwd":"/c"}},\
      "second":{"leaf":{"cwd":"/d","agent":{"command":"claude","sessionId":"s-d"}}}}}}},"explicitTitle":"api"},\
      {"tree":{"leaf":{"cwd":"/e"}}}]}]}
      """
    try Data(v3.utf8).write(to: tmp)

    let loaded = try XCTUnwrap(WorkspacePersistence.load())
    let ws = loaded.workspaces[0]
    XCTAssertEqual(
      ws.tabs,
      [
        TabState(cwd: "/a", agent: nil, explicitTitle: "first"),
        TabState(cwd: "/b", agent: nil, explicitTitle: "api"),
        TabState(cwd: "/c", agent: nil, explicitTitle: nil),
        TabState(
          cwd: "/d", agent: AgentSession(command: "claude", sessionId: "s-d"), explicitTitle: nil),
        TabState(cwd: "/e", agent: nil, explicitTitle: nil),
      ], "葉の順（深さ優先）・明示タイトルは先頭の葉だけ・agent は先頭以外の葉でも葉ごとに引き継ぐ")
    XCTAssertEqual(ws.activeTab, 1, "旧アクティブ（index 1）の先頭葉が新 index 1")
  }

  func testLegacyActiveTabMapsToFirstLeafOfOldActiveTab() throws {
    let tmp = try workspacesFile()
    let v3 = """
      {"version":3,"activeWorkspace":0,"workspaces":[\
      {"name":"default","rootPath":"/r","activeTab":1,"tabs":[\
      {"tree":{"split":{"vertical":true,"ratio":0.5,\
      "first":{"leaf":{"cwd":"/a"}},"second":{"leaf":{"cwd":"/b"}}}}},\
      {"tree":{"leaf":{"cwd":"/c"}}}]}]}
      """
    try Data(v3.utf8).write(to: tmp)
    let loaded = try XCTUnwrap(WorkspacePersistence.load())
    XCTAssertEqual(loaded.workspaces[0].tabs.map(\.cwd), ["/a", "/b", "/c"])
    XCTAssertEqual(loaded.workspaces[0].activeTab, 2, "前の分割タブの 2 葉ぶんずれる")
  }

  func testLegacyLeafWithoutCwdFallsBackToRootPath() throws {
    let tmp = try workspacesFile()
    let v3 = """
      {"version":3,"activeWorkspace":0,"workspaces":[\
      {"name":"default","rootPath":"/root","activeTab":0,"tabs":[{"tree":{"leaf":{}}}]}]}
      """
    try Data(v3.utf8).write(to: tmp)
    let loaded = try XCTUnwrap(WorkspacePersistence.load())
    XCTAssertEqual(loaded.workspaces[0].tabs.map(\.cwd), ["/root"])
  }

  func testLegacyFileKeepsOtherFields() throws {
    let tmp = try workspacesFile()
    let v3 = """
      {"version":3,"activeWorkspace":1,"windowSize":{"width":700,"height":400},"workspaces":[\
      {"name":"a","rootPath":"/a","activeTab":0,"tabs":[{"tree":{"leaf":{}}}],"lastUsedAt":123},\
      {"name":"b","rootPath":"/b","activeTab":0,"tabs":[]}]}
      """
    try Data(v3.utf8).write(to: tmp)
    let loaded = try XCTUnwrap(WorkspacePersistence.load())
    XCTAssertEqual(loaded.activeWorkspace, 1)
    XCTAssertEqual(loaded.windowSize, WindowSize(width: 700, height: 400))
    XCTAssertEqual(loaded.workspaces[0].lastUsedAt, Date(timeIntervalSinceReferenceDate: 123))
    XCTAssertEqual(loaded.workspaces[1].tabs, [], "0 タブの休眠 workspace はそのまま")
  }

  func testEveryWorkspaceStateCodingKeyRoundTrips() throws {
    var override = SettingsLayer()
    override[SettingKeys.fontSize] = 20
    let full = WorkspaceState(
      name: "w", rootPath: "/w", activeTab: 0,
      tabs: [TabState(cwd: "/w", agent: nil, explicitTitle: nil)],
      groups: [GroupState(root: "/w", editor: EditorState(search: SearchQuery(pattern: "x")))],
      lastUsedAt: Date(timeIntervalSinceReferenceDate: 123), settingsOverride: override,
      lastWorktreeBase: "origin/main")
    let data = try JSONEncoder().encode(full)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    for key in WorkspaceState.CodingKeys.allCases {
      XCTAssertNotNil(object[key.rawValue], "\(key) が encode に現れない")
    }
    XCTAssertEqual(try JSONDecoder().decode(WorkspaceState.self, from: data), full)
  }
}
