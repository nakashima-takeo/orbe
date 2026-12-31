import Foundation
import OrbeSessionLog
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessRuntimeAndTerminationTests {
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

  func testTerminatingGuardBlocksOpenTabAndWorktreeLanding() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    defer { wc.session.finalizeHarnessForTermination() }

    wc.session.beginTerminationGuard()
    XCTAssertNil(wc.session.openTab(workspaceIndex: 0, cwd: repo.root))
    XCTAssertNil(
      wc.session.openResumedTab(
        AgentSession(command: "claude", sessionId: "sess-1"), workspaceIndex: 0, cwd: repo.root,
        openedByJob: false))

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

  func testQuitWithoutLiveHarnessesStopsControlServerAndCancelsWindowLaunchPrune() throws {
    let adaptersDir = try harnessAdaptersFolder()
    try AdapterSupport.seedManagedBinary(
      in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let staleGen = adaptersDir.appendingPathComponent(
      "claude/versions/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: staleGen, withIntermediateDirectories: true)

    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    defer { wc.session.finalizeHarnessForTermination() }

    ControlServer.shared.start(wc)
    ControlServer.shared.queue.sync {}
    defer { ControlServer.shared.stop() }
    let path = ControlServer.shared.socketPath
    XCTAssertFalse(path.isEmpty)
    XCTAssertTrue(ControlServer.shared.target === wc.session)

    let delegate = AppDelegate.failingOnConfirmation()
    var replies: [Bool] = []
    delegate.replyToShouldTerminate = { replies.append($0) }

    let pruneTask = try XCTUnwrap(wc.pruneUnusedHarnessAdaptersOnLaunch())
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateLater)
    XCTAssertTrue(pruneTask.isCancelled, "起動時旧世代回収タスクを同期キャンセルする")
    XCTAssertTrue(wc.isTerminatingHarness)
    XCTAssertNil(ControlServer.shared.target, "ControlServer を同期停止する")
    XCTAssertTrue(ControlServer.shared.socketPath.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))

    Support.awaitMainVoid { await pruneTask.value }
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: staleGen.path),
      "起動時旧世代回収タスクが同期キャンセルされ旧世代が残存する")
    pumpMain(until: { delegate.terminationState == .readyToTerminate }, "終了が確定しない")
    XCTAssertEqual(replies, [true])
    wc.session.finalizeHarnessForTermination()
  }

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
    defer { wc.session.finalizeHarnessForTermination() }

    wc.sessionLog.record(
      SessionEvent(
        ts: Date(), kind: .closed(origin: .process, reason: nil, title: nil),
        workspace: .init(name: "main", rootPath: repo.root), cwd: repo.root,
        agent: try XCTUnwrap(
          SessionEvent.Agent(command: "orbe-test-agent", sessionId: "term-guard-1"))))

    wc.showWorktreePalette()
    pumpMain(
      until: { wc.model.worktreePaletteProvider?.facts.repo != nil }, "WorktreePalette repo 準備")
    let palette = try XCTUnwrap(wc.model.worktreePalette)
    let worktreeBase = try XCTUnwrap(wc.model.worktreePaletteProvider?.facts.worktreeBase)
    let staleWtPath = WorktreePathTemplate.resolve(
      template: WorktreePathTemplate.defaultTemplate,
      repoPath: worktreeBase,
      slug: WorktreePathTemplate.slug(forBranch: "feat/stale-guard"))

    wc.session.beginTerminationGuard()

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
    palette.onExecute(.newBranch(name: "feat/blocked-entry", base: .defaultBranch), nil)
    XCTAssertFalse(palette.isPreparing, "onExecute 入口ガードが prepareDirectory 起動前に遮断する")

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

    let cleanReq = CleanDeleteRequest(
      path: cleanWtPath, branch: "feat/clean-target", head: cleanHead, deleteBranch: true)
    let token = palette.clean.beginRun([cleanReq])
    palette.onCleanExecute([cleanReq], token)
    XCTAssertEqual(
      palette.clean.run?.states, [.pending], "onCleanExecute 入口ガードが WorktreeCleaner 起動前に遮断する")
    XCTAssertTrue(FileManager.default.fileExists(atPath: cleanWtPath), "掃除対象 worktree を削除しない")
  }

  private func assertSessionRestorationsBlocked(in wc: WindowController) throws {
    wc.showClosedAgentsPalette()
    let closedPalette = try XCTUnwrap(wc.model.closedAgentsPalette)
    XCTAssertEqual(closedPalette.rows.map(\.item.anchorKey), ["terminal:term-guard-1"])
    closedPalette.activate()
    XCTAssertEqual(wc.presentedOverlay, .none)
    XCTAssertTrue(wc.workspaces[0].tabs.isEmpty, "ClosedAgents の .terminal 復元を遮断")

    XCTAssertNil(
      wc.session.restoreDormantTab(
        TabState(cwd: repo.root, agent: nil, explicitTitle: nil), intoWorkspaceAt: 0),
      "終了ガード中は restoreDormantTab が nil を返す")
    XCTAssertTrue(wc.workspaces[0].tabs.isEmpty)

    let restoreResult = wc.session.controlRestoreSessions(
      sessionIds: ["term-guard-1"], openedByJob: false)
    if case .failure(let error) = restoreResult {
      XCTAssertEqual(error.code, ControlServer.applicationTerminating.code)
      XCTAssertEqual(error.message, ControlServer.applicationTerminating.message)
    } else {
      XCTFail("applicationTerminating を期待: \(restoreResult)")
    }
    XCTAssertTrue(wc.workspaces[0].tabs.isEmpty)
  }

  func assertRemovalBlockerPreservesWorkspaceConfig(in wc: WindowController) throws {
    wc.session.ensureHome()
    let homeIdx = try XCTUnwrap(wc.store.homeIndex)
    let homeId = wc.workspaces[homeIdx].id
    let mainIdx = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "main" })
    let mainId = wc.workspaces[mainIdx].id
    try wc.harnessConfigStore.setInstruction("home-rule", scope: .workspace(homeId))
    try wc.harnessConfigStore.setInstruction("main-rule", scope: .workspace(mainId))

    wc.session.closeWorkspace(99, origin: .controlAPI)
    wc.session.closeWorkspace(homeIdx, origin: .controlAPI)
    XCTAssertEqual(wc.store.removalBlocker(homeIdx), .home)
    XCTAssertEqual(wc.harnessConfigStore.instruction(scope: .workspace(homeId)), "home-rule")

    let keepIdx = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "keep" })
    wc.session.closeWorkspace(keepIdx, origin: .controlAPI)
    let lastRegularIdx = try XCTUnwrap(wc.workspaces.firstIndex { $0.id == mainId })
    XCTAssertEqual(wc.store.removalBlocker(lastRegularIdx), .lastRegularWorkspace)
    wc.session.closeWorkspace(lastRegularIdx, origin: .controlAPI)
    XCTAssertEqual(wc.harnessConfigStore.instruction(scope: .workspace(mainId)), "main-rule")
  }
}
