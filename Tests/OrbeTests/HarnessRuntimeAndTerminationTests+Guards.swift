import Foundation
import OrbeSessionLog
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

    let pruneTask = try XCTUnwrap(wc.pruneUnusedHarnessAdaptersOnLaunch())
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateNow)
    XCTAssertTrue(
      pruneTask.isCancelled, ".terminateNow 経路でも起動時旧世代回収タスクを同期キャンセルする")
    XCTAssertEqual(delegate.terminationState, .readyToTerminate)
    XCTAssertTrue(wc.isTerminatingHarness)
    XCTAssertNil(ControlServer.shared.target, ".terminateNow でも ControlServer を同期停止する")
    ControlServer.shared.queue.sync {}
    XCTAssertFalse(FileManager.default.fileExists(atPath: ControlServer.shared.socketPath))

    Support.awaitMainVoid { await pruneTask.value }
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: staleGen.path),
      ".terminateNow 経路でも起動時旧世代回収タスクが同期キャンセルされ旧世代が残存する")
    wc.finalizeHarnessForTermination()
  }

  /// `.shuttingDown`（終了ガード）中は `WorktreePalette` の `onExecute`・`onSettleStale`・
  /// `onCleanExecute` 入口、および `ClosedAgents` `.terminal` 復元・`restoreDormantTab`・
  /// `controlRestoreSessions` のすべてを遮断することを守る。
  func testTerminatingGuardBlocksWorktreeEntriesClosedAgentsAndRestoreSessions() throws {
    repo.addOrigin()
    XCTAssertTrue(repo.git(["branch", "feat/stale-guard"]).isSuccess)
    XCTAssertTrue(repo.git(["push", "-q", "-u", "origin", "feat/stale-guard"]).isSuccess)
    try repo.advanceOrigin(writing: "stale.txt", "ahead\n", onto: "feat/stale-guard")
    let staleHeadBefore = repo.git(["rev-parse", "feat/stale-guard"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)

    let cleanWtPath = TestScratch.caseDir.appendingPathComponent("clean-guard-wt").path
    XCTAssertTrue(
      repo.git(["worktree", "add", "-q", cleanWtPath, "-b", "feat/clean-target"]).isSuccess)
    let cleanHead = repo.git(["rev-parse", "feat/clean-target"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)

    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    defer { wc.finalizeHarnessForTermination() }

    wc.sessionLog.record(
      SessionEvent(
        ts: Date(), kind: .closed(origin: .process, reason: nil, title: nil),
        workspace: .init(name: "main", rootPath: repo.root), cwd: repo.root,
        agent: .init(command: "orbe-test-agent", sessionId: "term-guard-1")))

    wc.showWorktreePalette()
    pumpMain(
      until: { wc.model.worktreePaletteProvider?.facts.repo != nil }, "WorktreePalette repo 準備")
    let palette = try XCTUnwrap(wc.model.worktreePalette)
    let worktreeBase = try XCTUnwrap(wc.model.worktreePaletteProvider?.facts.worktreeBase)
    let staleWtPath = WorktreePathTemplate.resolve(
      template: WorktreePathTemplate.defaultTemplate,
      repoPath: worktreeBase,
      slug: WorktreePathTemplate.slug(forBranch: "feat/stale-guard"))

    wc.beginTerminationGuard()

    try assertWorktreePaletteEntriesBlocked(
      palette: palette, staleWtPath: staleWtPath, staleHeadBefore: staleHeadBefore,
      cleanWtPath: cleanWtPath, cleanHead: cleanHead)
    try assertSessionRestorationsBlocked(in: wc)
  }

  private func assertWorktreePaletteEntriesBlocked(
    palette: WorktreePaletteModel,
    staleWtPath: String,
    staleHeadBefore: String,
    cleanWtPath: String,
    cleanHead: String
  ) throws {
    // 1. onExecute 入口: .newBranch でも isPreparing == false のまま prepareDirectory へ進まない。
    palette.onExecute(.newBranch(name: "feat/blocked-entry", base: .defaultBranch), nil)
    XCTAssertFalse(palette.isPreparing, "onExecute 入口ガードが prepareDirectory 起動前に遮断する")

    // 2. onSettleStale 入口: .asIs（worktree 作成）・.refreshed（fast-forward）とも実行しない。
    let upstream = GitUpstream(
      short: "origin/feat/stale-guard", ref: "refs/remotes/origin/feat/stale-guard",
      remote: "origin", remoteRef: "refs/heads/feat/stale-guard",
      track: .counts(ahead: 0, behind: 1))
    let sync = try XCTUnwrap(
      WorktreeBranchSync(
        GitBranch(name: "feat/stale-guard", relativeDate: "1m", upstream: upstream, pushRemote: nil)
      ))
    palette.enterRefresh(sync: sync, relativeDate: "1m", firstInput: nil)
    palette.onSettleStale(.asIs, sync)
    palette.onSettleStale(.refreshed, sync)
    XCTAssertTrue(
      holds(for: 0.3) {
        !FileManager.default.fileExists(atPath: staleWtPath) && palette.refresh?.phase == .choosing
      }, "onSettleStale 入口ガードが worktree 作成・fast-forward を遮断する")
    let staleHeadAfter = repo.git(["rev-parse", "feat/stale-guard"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertEqual(staleHeadAfter, staleHeadBefore, "終了ガード中は fast-forward で ref を進めない")

    // 3. onCleanExecute 入口: 同期で WorktreeCleaner 起動前に遮断され .pending のまま worktree を保護。
    let cleanReq = CleanDeleteRequest(
      path: cleanWtPath, branch: "feat/clean-target", head: cleanHead, deleteBranch: true)
    let token = palette.clean.beginRun([cleanReq])
    palette.onCleanExecute([cleanReq], token)
    XCTAssertEqual(
      palette.clean.run?.states, [.pending], "onCleanExecute 入口ガードが WorktreeCleaner 起動前に遮断する")
    XCTAssertTrue(FileManager.default.fileExists(atPath: cleanWtPath), "掃除対象 worktree を削除しない")
  }

  private func assertSessionRestorationsBlocked(in wc: WindowController) throws {
    // 1. ClosedAgents .terminal 復元はパレット閉鎖のみで新規タブを起動しない。
    wc.showClosedAgentsPalette()
    let closedPalette = try XCTUnwrap(wc.model.closedAgentsPalette)
    XCTAssertEqual(closedPalette.items.map(\.anchorKey), ["terminal:term-guard-1"])
    closedPalette.activate()
    XCTAssertEqual(wc.presentedOverlay, .none)
    XCTAssertTrue(wc.workspaces[0].tabs.isEmpty, "ClosedAgents の .terminal 復元を遮断")

    // 2. restoreDormantTab は nil を返してタブを追加しない。
    XCTAssertNil(
      wc.restoreDormantTab(
        TabState(cwd: repo.root, agent: nil, explicitTitle: nil), intoWorkspaceAt: 0),
      "終了ガード中は restoreDormantTab が nil を返す")
    XCTAssertTrue(wc.workspaces[0].tabs.isEmpty)

    // 3. controlRestoreSessions は -32000 "application is terminating" で拒否しタブ・WS を増やさない。
    let restoreResult = wc.controlRestoreSessions(sessionIds: ["term-guard-1"])
    if case .failure(let error) = restoreResult {
      XCTAssertEqual(error.code, ControlServer.applicationTerminating.code)
      XCTAssertEqual(error.message, ControlServer.applicationTerminating.message)
    } else {
      XCTFail("applicationTerminating を期待: \(restoreResult)")
    }
    XCTAssertTrue(wc.workspaces[0].tabs.isEmpty)
  }

  /// Home workspace および最後の通常 workspace の `removalBlocker` 拒否時に、
  /// 当該 workspace 自身の役割の優先順・ローカル指示が誤回収されないことを検証する。
  func assertRemovalBlockerPreservesWorkspaceConfig(
    in wc: WindowController, assignment: [HarnessFallbackCandidate]
  ) throws {
    wc.ensureHome()
    let homeIdx = try XCTUnwrap(wc.store.homeIndex)
    let homeId = wc.workspaces[homeIdx].id
    let mainIdx = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "main" })
    let mainId = wc.workspaces[mainIdx].id
    try wc.harnessConfigStore.setRoleFallbackPriority(
      assignment, for: "reviewer", scope: .workspace(homeId))
    try wc.harnessConfigStore.setInstruction("home-rule", scope: .workspace(homeId))
    try wc.harnessConfigStore.setRoleFallbackPriority(
      assignment, for: "reviewer", scope: .workspace(mainId))
    try wc.harnessConfigStore.setInstruction("main-rule", scope: .workspace(mainId))

    wc.closeWorkspace(99, origin: .controlAPI)
    wc.closeWorkspace(homeIdx, origin: .controlAPI)
    XCTAssertEqual(wc.store.removalBlocker(homeIdx), .home)
    XCTAssertEqual(
      wc.harnessConfigStore.snapshot().fallback.workspaceRoleChains[homeId]?["reviewer"], assignment
    )
    XCTAssertEqual(wc.harnessConfigStore.instruction(scope: .workspace(homeId)), "home-rule")

    let keepIdx = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "keep" })
    wc.closeWorkspace(keepIdx, origin: .controlAPI)
    let lastRegularIdx = try XCTUnwrap(wc.workspaces.firstIndex { $0.id == mainId })
    XCTAssertEqual(wc.store.removalBlocker(lastRegularIdx), .lastRegularWorkspace)
    wc.closeWorkspace(lastRegularIdx, origin: .controlAPI)
    XCTAssertEqual(
      wc.harnessConfigStore.snapshot().fallback.workspaceRoleChains[mainId]?["reviewer"], assignment
    )
    XCTAssertEqual(wc.harnessConfigStore.instruction(scope: .workspace(mainId)), "main-rule")
  }
}
