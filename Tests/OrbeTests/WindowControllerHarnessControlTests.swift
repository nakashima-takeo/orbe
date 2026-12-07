import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `WindowController` におけるハーネスタブ向け制御 API 契約（`list_tabs` の `kind`/`reportedTitle`・
/// `list_workspaces`・`activate_workspace`・`focus_tab`・単独連 `open_file`/`open_diff`・`caller` 部分適用・
/// 確認なし `close_tab`/`remove_workspace` および終了確定後 `-32000` 拒否）を守る。
///
/// 壊れると何が起きるか。外部クライアントがタブ種別を判別できず端末専用動詞を試し撃ちする。
/// ハーネス起点タスクが端末会話再開へ誤結線される。終了確定後の制御 API 要求で二重閉鎖が起きる。
@MainActor
final class WindowControllerHarnessControlTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  private var wire: ControlWire?

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  override func tearDown() {
    wire?.teardown()
    wire = nil
    super.tearDown()
  }

  private func restore(_ active: Int, _ workspaces: [WorkspaceState]) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: active, workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let window = OrbeWindowFake()
    window.isKey = true
    return WindowController(window: window)
  }

  private func seedConversation(id: UUID, cwd: String, title: String) {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let now = Date(timeIntervalSince1970: 1_760_000_000)
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id.uuidString, cwd: cwd, workspaceId: UUID(), workspaceRootPath: cwd,
          title: title, createdAt: now, updatedAt: now, clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
              model: "fake-small", agentSessionId: "a1", startSeq: 0,
              newEntries: [.message(text: "hi")])
          ])))
  }

  /// `list_tabs` が `kind`・`reportedTitle`・`null` 端末属性を返し、`list_workspaces`/`activate_workspace` が休眠ハーネスを維持する。
  func testListTabsWorkspacesAndActivateWorkspaceForMixedTabs() throws {
    let dir = TestScratch.caseDir.path
    let frontHarnessId = UUID()
    let bgHiddenHarnessId = UUID()
    seedConversation(id: frontHarnessId, cwd: dir, title: "仕様検討")

    let wc = try restore(
      0,
      [
        WorkspaceState(
          name: "front", rootPath: dir, activeTab: 0,
          tabs: [
            .harness(cwd: dir, conversationId: frontHarnessId, explicitTitle: "別名"),
            .terminal(cwd: dir),
          ]),
        WorkspaceState(
          name: "bg", rootPath: dir, activeTab: 0,
          tabs: [
            .terminal(cwd: dir, agent: AgentSession(command: "claude", sessionId: "s-1")),
            .harness(cwd: dir, conversationId: bgHiddenHarnessId),
          ]),
      ])
    defer { wc.finalizeHarnessForTermination() }

    let rows = try wc.controlListTabs(workspaceId: nil).get()
    let frontHarness = try XCTUnwrap(rows.first { ($0["kind"] as? String) == "harness" })
    XCTAssertEqual(frontHarness["title"] as? String, "仕様検討", "explicitTitle でなく conversationTitle")
    XCTAssertTrue(frontHarness["agentState"] is NSNull)
    XCTAssertTrue(frontHarness["agentSessionId"] is NSNull)
    XCTAssertEqual(frontHarness["active"] as? Bool, true)

    let frontTerm = rows[1]
    XCTAssertEqual(frontTerm["kind"] as? String, "terminal")

    let wsRows = wc.controlListWorkspaces()
    let bgRow = try XCTUnwrap(wsRows.first { ($0["name"] as? String) == "bg" })
    XCTAssertEqual(bgRow["tabCount"] as? Int, 2)
    XCTAssertEqual(bgRow["dormantAgentCount"] as? Int, 1, "休眠ハーネスは dormantAgentCount に含めない")

    let bgWs = try XCTUnwrap(wc.workspaces.first { $0.name == "bg" })
    let activated = try XCTUnwrap(wc.controlActivateWorkspace(workspaceId: bgWs.id))
    XCTAssertEqual(activated.tabIds, bgWs.tabs.map(\.id))
    nextTurn()
    XCTAssertFalse(bgWs.tabs[1].activated, "activate_workspace でも隠れハーネスは休眠維持")
  }

  /// `focus_tab` は背景 WS の休眠ハーネスを選択・DB 再結合し、ホスト面（`focusTarget` 含む）へフォーカスする。
  func testFocusTabRebindsDormantHarnessAndFocusesHostView() throws {
    let dir = TestScratch.caseDir.path
    let convId = UUID()
    seedConversation(id: convId, cwd: dir, title: "再結合済み")

    let wc = try restore(
      0,
      [
        WorkspaceState(name: "front", rootPath: dir, activeTab: 0, tabs: [.terminal(cwd: dir)]),
        WorkspaceState(
          name: "bg", rootPath: dir, activeTab: 0,
          tabs: [.harness(cwd: dir, conversationId: convId)]),
      ])
    defer { wc.finalizeHarnessForTermination() }

    let bgTab = wc.workspaces[1].tabs[0]
    let host = try XCTUnwrap(bgTab.harnessBody?.hostView)
    let result = wc.controlFocusTab(tabId: bgTab.id)
    guard case .success = result else { return XCTFail("\(result)") }

    XCTAssertEqual(wc.activeWorkspace, 1)
    XCTAssertEqual(bgTab.reportedTitle, "再結合済み")
    XCTAssertTrue(wc.window.firstResponder === host)
  }

  /// ハーネス単独連で `open_file` / `open_diff` が連共有エディターを開き、選択・フォーカスする。
  func testOpenFileAndOpenDiffWorkOnHarnessAloneGroup() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "changed\n")
    let wc = try restore(
      0,
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0,
          tabs: [.harness(cwd: repo.root, conversationId: UUID())])
      ])
    defer { wc.finalizeHarnessForTermination() }

    let tab = wc.current.tabs[0]
    guard case .success = wc.controlOpenFile(tabId: tab.id, path: "a.txt") else {
      return XCTFail("ハーネス単独連で open_file が成功する")
    }
    XCTAssertTrue(tab.group.view.isEditorOpen)
    XCTAssertEqual(
      tab.group.editor.activeDocument?.url, repo.url("a.txt").resolvingSymlinksInPath())

    guard case .success = wc.controlOpenDiff(tabId: tab.id, path: "a.txt", kind: .workingTree)
    else {
      return XCTFail("ハーネス単独連で open_diff が成功する")
    }
    XCTAssertEqual(
      tab.group.view.editor.diff?.id,
      EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree))
  }

  /// `caller: {tabId}` がハーネスタブのとき、共通属性（既定 WS / `directory`）のみ採用し端末属性は付与しない。
  func testCallerHarnessTabAppliesOnlyCommonAttributesToTaskAndWaitCondition() throws {
    let subDir = TestScratch.caseDir.appendingPathComponent("caller-sub", isDirectory: true)
    try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
    let wc = try restore(
      0,
      [
        WorkspaceState(name: "front", rootPath: TestScratch.caseDir.path, activeTab: 0, tabs: []),
        WorkspaceState(
          name: "target", rootPath: subDir.path, activeTab: 0,
          tabs: [.harness(cwd: subDir.path, conversationId: UUID())]),
      ])
    defer { wc.finalizeHarnessForTermination() }

    let targetWs = wc.workspaces[1]
    let harnessTab = targetWs.tabs[0]
    var draft = TaskDraft(title: "確認タスク")
    draft.waitingReason = "待ち"
    let added =
      try wc.controlAddTask(draft, workspaceId: nil, callerTabId: harnessTab.id).get()
      as? [String: Any]
    let task = try XCTUnwrap(added?["task"] as? [String: Any])
    let taskId = try XCTUnwrap(task["taskId"] as? Int)
    XCTAssertEqual(task["workspaceId"] as? String, targetWs.id.uuidString, "既定 WS を採用")
    XCTAssertTrue(task["createdBy"] == nil || task["createdBy"] is NSNull, "createdBy を付与しない")

    let req = WaitConditionRequest(
      description: "完了待ち", command: "exit 1", everyMinutes: 10,
      deadline: Date().addingTimeInterval(3600))
    let updated =
      try wc.controlSetWaitCondition(
        taskId: taskId, .set(req), callerTabId: harnessTab.id
      ).get() as? [String: Any]
    let wait = try XCTUnwrap((updated?["task"] as? [String: Any])?["waiting"] as? [String: Any])
    let cond = try XCTUnwrap(wait["condition"] as? [String: Any])
    XCTAssertEqual(cond["directory"] as? String, subDir.path, "caller.cwd を採用")
    XCTAssertTrue(cond["agent"] == nil || cond["agent"] is NSNull, "conversation を付与しない")
  }

  /// `close_tab` / `remove_workspace` は稼働中ハーネスを確認なしで同期停止・閉鎖記録し、終了確定後は `-32000` で拒否する。
  func testCloseTabAndRemoveWorkspaceCloseWithoutSheetAndRejectWhenTerminating() throws {
    let dir = TestScratch.caseDir.path
    let convId = UUID()
    let wc = try restore(
      0,
      [
        WorkspaceState(
          name: "ws1", rootPath: dir, activeTab: 0,
          tabs: [.harness(cwd: dir, conversationId: convId)]),
        WorkspaceState(name: "ws2", rootPath: dir, activeTab: 0, tabs: [.terminal(cwd: dir)]),
      ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let hub = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: convId.uuidString, cwd: dir, workspaceId: wc.workspaces[0].id,
          workspaceRootPath: dir, store: wc.harnessConversationStore))
    }
    let tabId: Int
    do {
      let tab = wc.workspaces[0].tabs[0]
      tab.harnessBody?.attachHub(hub)
      tabId = tab.id
    }
    hub.submitHuman("hello")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    let w = ControlWire(target: nil)
    wire = w
    w.send([
      "jsonrpc": "2.0", "id": 1, "method": "wait_for_event",
      "params": ["kinds": ["tab_closed"], "tabId": tabId],
    ])
    w.barrier()

    guard case .success = wc.controlCloseTab(tabId: tabId) else {
      return XCTFail("controlCloseTab が成功する")
    }
    XCTAssertNil(wc.window.attachedSheet, "制御 API 経由では確認シートを出さない")
    XCTAssertTrue(hub.isClosing, "同一ターンで同期停止開始される")
    let closedRow = try wc.harnessConversationStore.loadConversation(id: convId.uuidString)
    XCTAssertEqual(closedRow.closure?.origin, .controlAPI)
    _ = try XCTUnwrap(w.nextResponse())

    // 終了確定後は -32000（未知 ID は -32004、Home/最後 WS より先に終了中エラー）。
    wc.beginTerminationGuard()
    assertControlError(
      wc.controlCloseTab(tabId: wc.workspaces[1].tabs[0].id), code: -32000,
      message: "application is terminating")
    assertControlError(wc.controlCloseTab(tabId: 999_999), code: -32004)
    let homeWs = try XCTUnwrap(wc.workspaces.first { $0.id == wc.store.homeWorkspaceId })
    assertControlError(
      wc.controlRemoveWorkspace(workspaceId: homeWs.id), code: -32000,
      message: "application is terminating")
  }

  private func assertControlError(
    _ result: Result<Any, ControlError>, code: Int, message: String? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard case .failure(let err) = result else {
      return XCTFail("エラー \(code) を期待したが成功した", file: file, line: line)
    }
    XCTAssertEqual(err.code, code, file: file, line: line)
    if let message { XCTAssertEqual(err.message, message, file: file, line: line) }
  }

  /// [バグ疑い] キャッシュ `cwd` と DB 正本 `saved.cwd` が乖離した休眠ハーネス宛 `open_file` は正本連で開くべき。
  func testOpenFileOnDormantHarnessWithDivergedCwdOpensInCanonicalGroup() throws {
    let repoA = try TempGitRepo()
    let repoB = try TempGitRepo()
    try repoB.write("target.txt", "canonical\n")
    let convId = UUID()
    seedConversation(id: convId, cwd: repoB.root, title: "正本B")

    let wc = try restore(
      0,
      [
        WorkspaceState(
          name: "main", rootPath: repoA.root, activeTab: 0,
          tabs: [
            .terminal(cwd: repoA.root),
            .harness(cwd: repoA.root, conversationId: convId),
          ])
      ])
    defer { wc.finalizeHarnessForTermination() }

    let harnessTab = wc.current.tabs[1]
    XCTExpectFailure("controlOpenFile が showInEditor 前の旧キャッシュ cwd/group で開くため、兄弟タブ残存時に旧連へ置き去りになる") {
      guard case .success = wc.controlOpenFile(tabId: harnessTab.id, path: "target.txt") else {
        return XCTFail("正本 cwd からの相対パス target.txt を開けるべき")
      }
      XCTAssertEqual(
        harnessTab.group.editor.activeDocument?.url,
        repoB.url("target.txt").resolvingSymlinksInPath())
    }
  }

  /// [バグ疑い] キャッシュ `cwd` と DB 正本 `saved.cwd` が乖離した休眠ハーネス宛 `open_diff` は正本 worktree を受理すべき。
  func testOpenDiffOnDormantHarnessWithDivergedCwdAcceptsCanonicalWorktree() throws {
    let repoA = try TempGitRepo()
    let repoB = try TempGitRepo()
    try repoB.write("a.txt", "modified-in-b\n")
    let convId = UUID()
    seedConversation(id: convId, cwd: repoB.root, title: "正本B")

    let wc = try restore(
      0,
      [
        WorkspaceState(
          name: "main", rootPath: repoA.root, activeTab: 0,
          tabs: [
            .terminal(cwd: repoA.root),
            .harness(cwd: repoA.root, conversationId: convId),
          ])
      ])
    defer { wc.finalizeHarnessForTermination() }

    let harnessTab = wc.current.tabs[1]
    XCTExpectFailure(
      "controlOpenDiff が showInEditor 前の旧 group.key で判定するため正本 worktree を -32000 で拒否する"
    ) {
      let result = wc.controlOpenDiff(
        tabId: harnessTab.id, path: repoB.url("a.txt").path, kind: .workingTree)
      guard case .success = result else {
        return XCTFail("正本 worktree の diff を受理すべき: \(result)")
      }
    }
  }
}
