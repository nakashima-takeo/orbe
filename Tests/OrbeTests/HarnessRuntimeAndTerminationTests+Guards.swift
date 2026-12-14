import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessRuntime.markTerminating()` の一括終了ガードと、`.shuttingDown` 窓における
/// `openTab` / `openResumedTab` / `controlStartTask` / `beginTaskWork` / `WorktreePalette`
/// 着地の `isTerminatingHarness` 遮断を守る。
extension HarnessRuntimeAndTerminationTests {
  /// `beginShutdownAll()` 単独呼出でも `markTerminating()` 経由で `runtime.isTerminating`・
  /// `hubRegistry.isTerminating`・`adapterCoordinator.isTerminating` が分裂せず一致することを守る。
  func testBeginShutdownAllMarksBothHubAndCoordinatorTerminating() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }

    XCTAssertFalse(runtime.isTerminating)
    let task = runtime.beginShutdownAll()
    XCTAssertTrue(runtime.isTerminating)
    XCTAssertTrue(runtime.hubRegistry.isTerminating)
    XCTAssertTrue(runtime.adapterCoordinator.isTerminating)
    XCTAssertNil(runtime.pruneUnusedAdaptersOnLaunch(), "終了ガード後は起動時 prune を起動しない")
    Support.awaitMainVoid { await task.value }
  }

  /// 終了ガード発火後は `openTab`・`openResumedTab`・`controlStartTask`・進行中 `start_task` の
  /// `beginTaskWork` 着地・`WorktreePalette` 完了着地のいずれもタブ生成と `tasks.json` 更新を行わない。
  func testTerminatingGuardBlocksOpenTabStartTaskAndWorktreeLanding() throws {
    var global = SettingsLayer()
    global[SettingKeys.agentCommandClaude] = "/bin/echo fake-claude"
    SettingsPersistence.saveGlobal(global)
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    defer { wc.finalizeHarnessForTermination() }

    let task = try wc.taskStore.add(
      TaskDraft(title: "termination guard task", workspace: wc.workspaces[0].id))
    let initialStatus = task.status

    // 1. 非同期 start_task の worktree 準備が着地する前に終了ガードが入ると beginTaskWork が拒否する。
    var asyncOutcome: Result<Any, ControlError>?
    wc.controlStartTask(TaskStartRequest(taskId: task.id, branch: "feat/terminating")) {
      asyncOutcome = $0
    }
    wc.beginTerminationGuard()
    pumpMain(until: { asyncOutcome != nil }, "非同期 start_task が終了拒否で完結する")
    if case .failure(let error) = asyncOutcome {
      XCTAssertEqual(error.code, ControlServer.applicationTerminating.code)
      XCTAssertEqual(error.message, ControlServer.applicationTerminating.message)
    } else {
      XCTFail("applicationTerminating を期待: \(String(describing: asyncOutcome))")
    }
    let memTask = try XCTUnwrap(wc.taskStore.tasks.first(where: { $0.id == task.id }))
    XCTAssertEqual(memTask.status, initialStatus)
    XCTAssertNil(memTask.worktree, "拒否時に worktree を紐付けない")
    let persistedTask = try XCTUnwrap(
      TaskPersistence.load()?.tasks.first(where: { $0.id == task.id }))
    XCTAssertEqual(persistedTask.status, initialStatus, "tasks.json の状態が改変されない")
    XCTAssertNil(persistedTask.worktree, "tasks.json に worktree が書き込まれない")
    XCTAssertTrue(wc.workspaces[0].tabs.isEmpty)

    // 2. 終了ガード発火後の同期入口（controlStartTask / openTab / openResumedTab / WorktreePalette）も遮断。
    var syncOutcome: Result<Any, ControlError>?
    wc.controlStartTask(TaskStartRequest(taskId: task.id, branch: "feat/after-guard")) {
      syncOutcome = $0
    }
    if case .failure(let error) = syncOutcome {
      XCTAssertEqual(error.code, ControlServer.applicationTerminating.code)
      XCTAssertEqual(error.message, ControlServer.applicationTerminating.message)
    } else {
      XCTFail("applicationTerminating を期待: \(String(describing: syncOutcome))")
    }
    XCTAssertNil(wc.openTab(workspaceIndex: 0, cwd: repo.root))
    XCTAssertNil(
      wc.openResumedTab(
        AgentSession(command: "claude", sessionId: "sess-1"), workspaceIndex: 0, cwd: repo.root))

    wc.showWorktreePalette()
    let palette = try XCTUnwrap(wc.model.worktreePalette)
    palette.onOpenWorktree(repo.root)
    nextTurn()
    XCTAssertNotNil(wc.model.worktreePalette, "openResolvedDirectory ガードがパレット閉鎖前に遮断する")
    XCTAssertTrue(wc.workspaces[0].tabs.isEmpty, "終了ガード中は WorktreePalette 着地でもタブを開かない")

    palette.onExecute(.directory(path: repo.root), nil)
    nextTurn()
    XCTAssertNotNil(wc.model.worktreePalette, "onExecute 非同期着地ガードも閉鎖前に遮断する")
    XCTAssertTrue(wc.workspaces[0].tabs.isEmpty)
  }

  /// 生存ハブ 0 件の `.terminateNow` 経路でも `AppDelegate.handleShouldTerminate` が
  /// `ControlServer.shared.stop()` と `WindowController.pruneUnusedHarnessAdaptersOnLaunch()` の
  /// 起動時回収タスク同期キャンセルを行い、旧世代ディレクトリを残存させることを守る。
  func testAppDelegateTerminateNowStopsControlServerAndCancelsWindowLaunchPrune() throws {
    let adaptersDir = try harnessAdaptersFolder()
    try AdapterSupport.seedManagedBinary(
      in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let staleGen = adaptersDir.appendingPathComponent(
      "claude/versions/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: staleGen, withIntermediateDirectories: true)

    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    defer { wc.finalizeHarnessForTermination() }

    ControlServer.shared.start(target: wc)
    ControlServer.shared.queue.sync {}
    defer { ControlServer.shared.stop() }
    XCTAssertTrue(ControlServer.shared.target === wc)

    let delegate = AppDelegate()
    delegate.confirmUnsaved = { _, _ in true }
    delegate.hasTerminalProcessForQuit = { false }

    wc.pruneUnusedHarnessAdaptersOnLaunch()
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateNow)
    XCTAssertEqual(delegate.terminationState, .readyToTerminate)
    XCTAssertTrue(wc.isTerminatingHarness)
    XCTAssertNil(ControlServer.shared.target, ".terminateNow でも ControlServer を同期停止する")
    ControlServer.shared.queue.sync {}
    XCTAssertFalse(FileManager.default.fileExists(atPath: ControlServer.shared.socketPath))

    nextTurn()
    wc.finalizeHarnessForTermination()
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: staleGen.path),
      ".terminateNow 経路でも起動時旧世代回収タスクが同期キャンセルされ旧世代が残存する")
  }

  /// Home workspace および最後の通常 workspace の `removalBlocker` 拒否時に、
  /// 当該 workspace 自身の役割割当・ローカル指示が誤回収されないことを検証する。
  func assertRemovalBlockerPreservesWorkspaceConfig(
    in wc: WindowController, assignment: HarnessRoleAssignment
  ) throws {
    wc.ensureHome()
    let homeIdx = try XCTUnwrap(wc.store.homeIndex)
    let homeId = wc.workspaces[homeIdx].id
    let mainIdx = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "main" })
    let mainId = wc.workspaces[mainIdx].id
    try wc.harnessConfigStore.setRoleAssignment(
      assignment, for: "reviewer", scope: .workspace(homeId))
    try wc.harnessConfigStore.setInstruction("home-rule", scope: .workspace(homeId))
    try wc.harnessConfigStore.setRoleAssignment(
      assignment, for: "reviewer", scope: .workspace(mainId))
    try wc.harnessConfigStore.setInstruction("main-rule", scope: .workspace(mainId))

    wc.closeWorkspace(99, origin: .controlAPI)
    wc.closeWorkspace(homeIdx, origin: .controlAPI)
    XCTAssertEqual(wc.store.removalBlocker(homeIdx), .home)
    XCTAssertEqual(
      wc.harnessConfigStore.roleAssignment(for: "reviewer", scope: .workspace(homeId)), assignment)
    XCTAssertEqual(wc.harnessConfigStore.instruction(scope: .workspace(homeId)), "home-rule")

    let keepIdx = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "keep" })
    wc.closeWorkspace(keepIdx, origin: .controlAPI)
    let lastRegularIdx = try XCTUnwrap(wc.workspaces.firstIndex { $0.id == mainId })
    XCTAssertEqual(wc.store.removalBlocker(lastRegularIdx), .lastRegularWorkspace)
    wc.closeWorkspace(lastRegularIdx, origin: .controlAPI)
    XCTAssertEqual(
      wc.harnessConfigStore.roleAssignment(for: "reviewer", scope: .workspace(mainId)), assignment)
    XCTAssertEqual(wc.harnessConfigStore.instruction(scope: .workspace(mainId)), "main-rule")
  }
}
