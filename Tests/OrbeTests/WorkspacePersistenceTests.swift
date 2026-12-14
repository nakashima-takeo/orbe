import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe

/// workspace 永続のロジック検証（libghostty 非依存）。
/// 復元単位の組み立ては WorkspaceTab を window 未接続で操作すれば surface を起こさず検証できる。
final class WorkspacePersistenceTests: OrbeTestCase {

  /// テストの復元では resume を起こさない（agent 付きタブの検証のみ）。
  private let noResume: WorkspaceTab.ResumeSpawn = { _, _ in nil }

  // MARK: - ウィンドウサイズ

  /// windowSize がディスク往復で保たれる。
  func testWindowSizeRoundTripThroughFile() {
    let original = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "w", rootPath: "/", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)])
      ],
      windowSize: WindowSize(width: 1024, height: 768))
    WorkspacePersistence.save(original)
    XCTAssertEqual(WorkspacePersistence.load(), original, "windowSize がディスク往復で保たれる")
  }

  // MARK: - 実ファイルへの save → load 往復（条件1+3: ディスク経由で全項目が保たれる）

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

  /// エージェントセッション（command + sessionId）がディスク往復で保たれる。
  func testAgentSessionRoundTripThroughFile() {
    let original = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "w", rootPath: "/", activeTab: 0,
          tabs: [
            TabState(
              cwd: "/p",
              agent: AgentSession(command: "claude", sessionId: "27d05777-57b4-4baa-9532-bc4cac"),
              explicitTitle: nil),
            TabState(cwd: "/q", agent: nil, explicitTitle: nil),
          ])
      ])
    WorkspacePersistence.save(original)
    XCTAssertEqual(
      WorkspacePersistence.load(), original,
      "agent セッション(command+sessionId)と agent 無しタブの混在がディスク往復で保たれる")
  }

  // MARK: - エージェントセッションの復元

  /// agent 付きタブは消費（materialize 開始）時に resumeSpawn へ解決を依頼し、起動指示を確定する。
  /// tabState は休眠中も消費後も agent セッションを保つ（再起動往復が冪等）。
  func testRestoreAgentTabResolvesResumeAndPreservesAgent() {
    var captured: AgentSession?
    let state = TabState(
      cwd: "/w", agent: AgentSession(command: "claude", sessionId: "abc-123"), explicitTitle: nil)
    let tab = WorkspaceTab.alone(
      restoring: state,
      resumeSpawn: { session, _ in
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

  /// resume を解決できなければ消費時に素のシェルへ落ち、以後の tabState に agent は付かない。
  /// セッション記録そのものは休眠のあいだ保持される（resume 可否は消費まで判定しない）。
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

  /// agent が command だけ（sessionId キー欠落）の永続ファイルも読め、sessionId は nil になる。
  /// decode を厳格化すると `load()` が全体 nil に倒れ、ユーザーの workspace 構成が既定で潰され
  /// 原本が quarantine される——欠落キーは常に緩和方向（エラーではなく nil）で受ける。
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

  /// sessionId を持たない同一性は、休眠でも稼働中でも tabState に書かない。resume 不能な記録を
  /// ディスクへ増やすと、次の起動で必ず素シェル化する死にチケットが永続する。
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

  // MARK: - ① 明示タイトル（TabState）の永続

  /// explicitTitle がディスク往復で保たれる。
  func testExplicitTitleRoundTripThroughFile() {
    let original = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "w", rootPath: "/", activeTab: 0,
          tabs: [
            TabState(cwd: "/p", agent: nil, explicitTitle: "build"),
            TabState(cwd: "/q", agent: nil, explicitTitle: nil),
          ])
      ])
    WorkspacePersistence.save(original)
    XCTAssertEqual(
      WorkspacePersistence.load(), original,
      "明示タイトルあり/なしの混在がディスク往復で保たれる")
  }

  // MARK: - 旧形式（v2 / v3）の平坦化移行

  /// 旧 v2 JSON（version:2・タブ＝素の分割ツリー）は load() が現行形式へ平坦化して受理する。
  /// 起動を通した現行バージョンへの書き直しは
  /// `WindowControllerRestoreTests.testLaunchFromLegacyV2FileRewritesToCurrentVersion` が持つ。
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

  /// 分割ツリーは葉ごとに 1 タブへ深さ優先順で展開する。明示タイトルは先頭の葉へ、agent は
  /// 載っていた葉へ（先頭以外でも落とさない）、`activeTab` は旧アクティブタブの先頭葉の新 index へ写す。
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

  /// 旧アクティブタブより前に分割タブがあれば、その葉数ぶん新 index がずれる。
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

  /// 葉の cwd が無ければ workspace の rootPath へ落とす（0 タブ時の新タブ cwd と同じ fallback）。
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

  /// 旧形式の他フィールド（lastUsedAt・windowSize・activeWorkspace）はそのまま写す。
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

  // MARK: - ボードの選択

  /// 「ボードを選んでいるか」の型の合わない値は「選んでいない」として読み、workspace は失わない。
  func testMalformedBoardSelectionReadsAsNotSelected() throws {
    let file = """
      {"version":\(WorkspacePersistence.version),"activeWorkspace":0,"workspaces":[\
      {"name":"a","rootPath":"/","activeTab":0,"boardSelected":"yes","tabs":[]}]}
      """
    try Data(file.utf8).write(to: workspacesFile())
    let loaded = try XCTUnwrap(WorkspacePersistence.load())
    XCTAssertEqual(loaded.workspaces.map(\.name), ["a"])
    XCTAssertEqual(loaded.workspaces.map(\.boardSelected), [false])
  }

  // MARK: - 全キーの往復

  /// 全フィールドを非既定にした WorkspaceState は、全キーが JSON に現れ、往復で等しい。
  /// 壊れると、手書きの encode に書き忘れたフィールドが黙って保存されず、再起動で消える。
  func testEveryWorkspaceStateCodingKeyRoundTrips() throws {
    var override = SettingsLayer()
    override[SettingKeys.fontSize] = 20
    let full = WorkspaceState(
      name: "w", rootPath: "/w", activeTab: 0, boardSelected: true,
      tabs: [TabState(cwd: "/w", agent: nil, explicitTitle: nil)],
      groups: [GroupState(root: "/w", editor: EditorState(search: SearchQuery(pattern: "x")))],
      lastUsedAt: Date(timeIntervalSinceReferenceDate: 123), settingsOverride: override,
      lastWorktreeBase: "origin/main", boardWidgets: [.automation])
    let data = try JSONEncoder().encode(full)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    for key in WorkspaceState.CodingKeys.allCases {
      XCTAssertNotNil(object[key.rawValue], "\(key) が encode に現れない")
    }
    XCTAssertEqual(try JSONDecoder().decode(WorkspaceState.self, from: data), full)
  }
}
