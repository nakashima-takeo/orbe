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
    let worktreeBase = TestScratch.caseDir.appendingPathComponent("wt-guard", isDirectory: true)
    try FileManager.default.createDirectory(at: worktreeBase, withIntermediateDirectories: true)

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
    XCTAssertEqual(wc.taskStore.tasks.first(where: { $0.id == task.id })?.status, initialStatus)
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
    XCTAssertTrue(wc.workspaces[0].tabs.isEmpty, "終了ガード中は WorktreePalette 着地でもタブを開かない")
  }
}
