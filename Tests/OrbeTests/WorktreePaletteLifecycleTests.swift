import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WorktreePaletteLifecycleTests: OrbeTestCase {
  private func controller(root: String) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: root, activeTab: 0, tabs: [])])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    return WindowController(window: OrbeWindowFake(), terminals: TabTerminalsFake())
  }

  private func open(_ wc: WindowController) throws -> WorktreePaletteModel {
    wc.showWorktreePalette()
    let palette = try XCTUnwrap(wc.model.worktreePalette)
    palette.chooseTarget(at: try XCTUnwrap(palette.targets.firstIndex(of: .shell)))
    return palette
  }

  private func assertProtected(
    _ wc: WindowController, tab: WorkspaceTab, file: StaticString = #filePath, line: UInt = #line
  ) {
    let overlay = wc.model.overlay
    XCTAssertTrue(wc.model.overlayMustStayOpen, file: file, line: line)
    wc.toggleAttentionPalette()
    wc.showAttentionPalette()
    wc.showSettingsPalette()
    wc.openHarnessAdapterSettings(focusing: .codex, sourceTab: tab)
    wc.openHarnessFallbackSettings()
    wc.showUpdateCheck()
    wc.showUpdateChanges()
    wc.showHarnessUsagePopover(for: tab)
    XCTAssertEqual(wc.model.overlay, overlay, file: file, line: line)
    XCTAssertNil(wc.session.pendingAdapterRetryTab, file: file, line: line)
    XCTAssertTrue(wc.updateState.toastVisible, file: file, line: line)
  }

  func testExternalActionsPreserveWorkInProgress() throws {
    let root = TestScratch.caseDir.path
    let wc = try controller(root: root)
    defer { wc.session.finalizeHarnessForTermination() }
    let opened = try XCTUnwrap(wc.session.openHarnessTab(workspaceIndex: 0, cwd: root))
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    XCTAssertNotNil(wc.harnessPopoverStream(for: tab))
    wc.updateState.markReady(.init(version: "9.9.9", notes: nil, date: nil, size: 1))
    wc.updateState.onCheckNow = { XCTFail("作業中の更新確認") }

    wc.showLanguageSelect {}
    assertProtected(wc, tab: tab)
    wc.showWorkspaceCreate(name: nil)
    XCTAssertNil(wc.model.languageSelect)
    let form = try XCTUnwrap(wc.model.workspaceCreate)
    form.onClone = { _, _, _ in }
    form.setSource(.clone)
    form.setCloneDir(root)
    form.setCloneURL("origin.git")
    form.submit()
    XCTAssertTrue(form.isCloning)
    assertProtected(wc, tab: tab)
    XCTAssertTrue(wc.model.workspaceCreate === form)

    let palette = try open(wc)
    XCTAssertNil(wc.model.workspaceCreate)
    palette.activate()
    XCTAssertTrue(palette.hasPendingActivation)
    assertProtected(wc, tab: tab)
    palette.pendingActivation = nil
    palette.isPreparing = true
    assertProtected(wc, tab: tab)
    palette.isPreparing = false
    palette.setSource(.staleSample)
    let sync = try XCTUnwrap(palette.items.first { $0.label == "release/0.9" }?.sync)
    palette.enterRefresh(sync: sync, relativeDate: "1d")
    XCTAssertFalse(wc.model.overlayMustStayOpen)
    palette.refresh?.beginUpdating()
    assertProtected(wc, tab: tab)
    palette.refresh?.beginCreating()
    assertProtected(wc, tab: tab)
    palette.leaveSubscreen()
    let request = CleanDeleteRequest(path: root, branch: nil, head: "a", deleteBranch: false)
    palette.clean.beginRun([request])
    assertProtected(wc, tab: tab)
    XCTAssertTrue(wc.model.worktreePalette === palette)
    palette.clean.endRun()
    wc.showHarnessUsagePopover(for: tab)
    XCTAssertEqual(wc.presentedOverlay, .harnessUsagePopover)
    XCTAssertNil(wc.model.worktreePaletteProvider)
    wc.dismissPalette()
  }

  func testSwitchReleasesProviderAndRejectsDetachedActions() throws {
    let root = TestScratch.caseDir.path
    let wc = try controller(root: root)
    defer { wc.session.finalizeHarnessForTermination() }
    let first = try open(wc)
    weak let provider = wc.model.worktreePaletteProvider
    XCTAssertNotNil(provider)
    wc.toggleAttentionPalette()
    XCTAssertEqual(wc.presentedOverlay, .attentionPalette)
    XCTAssertNil(wc.model.worktreePalette)
    XCTAssertNil(wc.model.worktreePaletteProvider)
    XCTAssertNil(provider)
    XCTAssertNotNil(wc.model.attentionPalette)

    let next = try open(wc)
    XCTAssertNil(wc.model.attentionPalette)
    first.onExecute(.directory(path: root), nil)
    first.onOpenWorktree(root)
    first.onOpenURL(URL(fileURLWithPath: root))
    first.onDismiss()
    XCTAssertTrue(TestIsolation.openedExternally.isEmpty)
    XCTAssertTrue(wc.model.worktreePalette === next)
    XCTAssertTrue(wc.current.tabs.isEmpty)
    wc.showSettingsPalette()
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette)
    XCTAssertNil(wc.model.worktreePalette)
    XCTAssertNil(wc.model.worktreePaletteProvider)
    wc.dismissPalette()
  }

  func testDetachedDismissalsAndPendingEnterCannotCloseNewPalette() throws {
    let root = TestScratch.caseDir.path
    let wc = try controller(root: root)
    defer { wc.session.finalizeHarnessForTermination() }
    wc.showHelp()
    let help = try XCTUnwrap(wc.model.help)
    wc.showAgentPalette()
    let agent = try XCTUnwrap(wc.model.agentPalette)
    XCTAssertNil(wc.model.help)
    let first = try open(wc)
    XCTAssertNil(wc.model.agentPalette)
    first.activate()
    XCTAssertTrue(first.hasPendingActivation)
    wc.dismissPalette()
    let next = try open(wc)

    help.onDismiss()
    agent.onDismiss?()
    first.setSource(.directory(root))
    XCTAssertFalse(first.hasPendingActivation)
    XCTAssertTrue(wc.model.worktreePalette === next)
    XCTAssertTrue(wc.current.tabs.isEmpty)
    wc.dismissPalette()
  }
}

extension WorktreePaletteLifecycleTests {
  private func openRepository(_ wc: WindowController) throws -> WorktreePaletteModel {
    let palette = try open(wc)
    pumpMain(
      until: { wc.model.worktreePaletteProvider?.facts.remoteFetchLanded == true }, timeout: 20)
    return palette
  }

  func testCreationSavesBaseAfterSwitchWithoutOpeningTab() throws {
    let repo = try TempGitRepo()
    let wc = try controller(root: repo.root)
    defer { wc.session.finalizeHarnessForTermination() }
    let palette = try openRepository(wc)
    palette.onExecute(.newBranch(name: "feature", base: .ref("main")), nil)
    XCTAssertTrue(palette.isPreparing)
    wc.showWorkspacePalette()
    let workspacePalette = try XCTUnwrap(wc.model.workspacePalette)

    pumpMain(until: { wc.current.lastWorktreeBase == "main" }, timeout: 20)
    XCTAssertTrue(
      repo.git(["worktree", "list", "--porcelain"]).stdoutText.contains("refs/heads/feature"))
    XCTAssertEqual(wc.presentedOverlay, .workspacePalette)
    XCTAssertTrue(wc.model.workspacePalette === workspacePalette)
    XCTAssertTrue(wc.current.tabs.isEmpty)
    wc.dismissPalette()
  }

  func testCreationCannotCloseReopenedPalette() throws {
    let repo = try TempGitRepo()
    let wc = try controller(root: repo.root)
    defer { wc.session.finalizeHarnessForTermination() }
    let first = try openRepository(wc)
    first.onExecute(.newBranch(name: "feature", base: .defaultBranch), nil)
    wc.dismissPalette()
    let next = try open(wc)
    next.query = "topic"
    let provider = try XCTUnwrap(wc.model.worktreePaletteProvider)
    nextTurn()
    let focus = next.focusToken

    pumpMain(until: { wc.current.lastWorktreeBase == "main" }, timeout: 20)
    XCTAssertTrue(wc.model.worktreePalette === next)
    XCTAssertTrue(wc.model.worktreePaletteProvider === provider)
    XCTAssertEqual(next.query, "topic")
    XCTAssertEqual(next.focusToken, focus)
    XCTAssertTrue(wc.current.tabs.isEmpty)
    XCTAssertTrue(first.isPreparing)
    wc.dismissPalette()
  }

  func testCreationFailureCannotChangeReopenedPalette() throws {
    let repo = try TempGitRepo()
    let wc = try controller(root: repo.root)
    defer { wc.session.finalizeHarnessForTermination() }
    let first = try openRepository(wc)
    weak let facts = wc.model.worktreePaletteProvider?.facts
    first.onExecute(.newBranch(name: "main", base: .defaultBranch), nil)
    wc.dismissPalette()
    XCTAssertNotNil(facts)
    let next = try open(wc)
    next.isPreparing = true

    pumpMain(until: { facts == nil }, timeout: 20)
    XCTAssertTrue(wc.model.worktreePalette === next)
    XCTAssertTrue(next.isPreparing)
    XCTAssertNil(next.errorMessage)
    XCTAssertNil(first.errorMessage)
    XCTAssertNil(wc.current.lastWorktreeBase)
    XCTAssertTrue(wc.current.tabs.isEmpty)
    wc.dismissPalette()
  }

  private func repositoryWithStaleBranch() throws -> String {
    let dir = TestScratch.caseDir.appendingPathComponent("pair")
    try WorktreeCreateBaseTests.pair.copy(to: dir)
    let local = dir.appendingPathComponent("local").path
    let origin = dir.appendingPathComponent("origin.git").path
    try GitFixtureTemplate.git(["remote", "set-url", "origin", origin], in: local)
    return local
  }

  func testBranchCheckCannotPresentRefreshInReopenedPalette() throws {
    let root = try repositoryWithStaleBranch()
    let wc = try controller(root: root)
    defer { wc.session.finalizeHarnessForTermination() }
    let first = try openRepository(wc)
    XCTAssertTrue(first.items.contains { $0.sync?.name == "stale" })
    first.onExecute(.localBranch(name: "stale"), nil)
    XCTAssertTrue(first.isPreparing)
    wc.dismissPalette()
    let next = try open(wc)
    nextTurn()
    XCTAssertNil(first.refresh)
    XCTAssertNil(next.refresh)
    XCTAssertTrue(wc.model.worktreePalette === next)
    XCTAssertTrue(wc.current.tabs.isEmpty)
    wc.dismissPalette()
  }

  func testRefreshFinishesWithoutChangingReopenedPalette() throws {
    try assertDetachedCreation(.refreshed)
  }

  func testLocalCreationFinishesWithoutChangingReopenedPalette() throws {
    try assertDetachedCreation(.asIs)
  }

  private func assertDetachedCreation(_ choice: WorktreePaletteStaleChoice) throws {
    let root = try repositoryWithStaleBranch()
    let wc = try controller(root: root)
    defer { wc.session.finalizeHarnessForTermination() }
    let first = try openRepository(wc)
    first.onExecute(.localBranch(name: "stale"), nil)
    pumpMain(until: { first.refresh != nil })
    let refresh = try XCTUnwrap(first.refresh)
    weak let facts = wc.model.worktreePaletteProvider?.facts
    first.confirmRefresh(choice)
    let phase = refresh.phase
    XCTAssertTrue(refresh.isBusy)
    wc.dismissPalette()
    XCTAssertNotNil(facts)
    let next = try open(wc)
    next.enterRefresh(sync: refresh.sync, relativeDate: refresh.relativeDate)

    pumpMain(until: { facts == nil }, timeout: 30)
    let path = root + "-worktrees/stale"
    XCTAssertTrue(FileManager.default.fileExists(atPath: path + "/stale-1.txt"))
    XCTAssertEqual(
      FileManager.default.fileExists(atPath: path + "/stale-2.txt"), choice == .refreshed)
    XCTAssertTrue(first.refresh === refresh)
    XCTAssertEqual(refresh.phase, phase)
    XCTAssertEqual(next.refresh?.phase, .choosing)
    XCTAssertTrue(wc.model.worktreePalette === next)
    XCTAssertTrue(wc.current.tabs.isEmpty)
    wc.dismissPalette()
  }

  func testRefreshFailureCannotChangeNewRefreshScreen() throws {
    let repo = try TempGitRepo()
    let wc = try controller(root: repo.root)
    defer { wc.session.finalizeHarnessForTermination() }
    let first = try openRepository(wc)
    first.setSource(.staleSample)
    let sync = try XCTUnwrap(first.items.first { $0.label == "release/0.9" }?.sync)
    first.enterRefresh(sync: sync, relativeDate: "1d")
    weak let facts = wc.model.worktreePaletteProvider?.facts
    first.confirmRefresh(.refreshed)
    XCTAssertEqual(first.refresh?.phase, .updating)
    wc.dismissPalette()
    XCTAssertNotNil(facts)
    let next = try open(wc)
    next.enterRefresh(sync: sync, relativeDate: "1d")

    pumpMain(until: { facts == nil }, timeout: 20)
    XCTAssertEqual(next.refresh?.phase, .choosing)
    XCTAssertEqual(first.refresh?.phase, .updating)
    XCTAssertTrue(wc.model.worktreePalette === next)
    XCTAssertTrue(wc.current.tabs.isEmpty)
    wc.dismissPalette()
  }
}

extension WorktreePaletteLifecycleTests {
  private func deletion(_ branch: String, in facts: WorktreeRepoFacts) throws -> CleanDeleteRequest
  {
    let worktree = try XCTUnwrap(facts.worktrees.first { $0.branch == branch })
    return CleanDeleteRequest(
      path: worktree.path, branch: worktree.branch, head: worktree.head, deleteBranch: false)
  }

  func testLeavingCancelsPendingDeletionsAndIsolatesReopenedPalette() throws {
    let repo = try TempGitRepo()
    _ = repo.addWorktree("running", branch: "running")
    _ = repo.addWorktree("pending", branch: "pending")
    let wc = try controller(root: repo.root)
    defer { wc.session.finalizeHarnessForTermination() }
    let first = try openRepository(wc)
    let facts = try XCTUnwrap(wc.model.worktreePaletteProvider?.facts)
    let key = try XCTUnwrap(facts.repo?.worktreeQueueKey)
    let running = try deletion("running", in: facts)
    let pending = try deletion("pending", in: facts)
    let requests = [running, pending]
    let token = first.clean.beginRun(requests)
    first.onCleanExecute(requests, token)
    pumpMain(until: { first.clean.run?.states == [.running, .pending] }, timeout: 20)
    wc.model.overlay = .worktreePalette
    XCTAssertTrue(wc.model.worktreePalette === first)
    XCTAssertFalse(token.isCancelled)

    wc.dismissPalette()
    XCTAssertTrue(token.isCancelled)
    XCTAssertEqual(first.clean.run?.states, [.running, .skipped])
    let next = try open(wc)
    let nextToken = next.clean.beginRun([running])
    var finished = false
    GitWorktreeQueue.enter(key) { _, leave in
      finished = true
      leave()
    }
    pumpMain(until: { finished }, timeout: 30)
    XCTAssertFalse(FileManager.default.fileExists(atPath: running.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: pending.path))
    XCTAssertEqual(first.clean.run?.states, [.running, .skipped])
    XCTAssertTrue(wc.model.worktreePalette === next)
    XCTAssertTrue(next.clean.runToken === nextToken)
    XCTAssertEqual(next.clean.run?.states, [.pending])
    XCTAssertEqual(next.clean.phase, .deleting)
    wc.dismissPalette()
  }

  func testCleanProgressAndCompletionRequireTheSameRun() throws {
    let repo = try TempGitRepo()
    _ = repo.addWorktree("feature", branch: "feature")
    let wc = try controller(root: repo.root)
    defer { wc.session.finalizeHarnessForTermination() }
    let palette = try openRepository(wc)
    let facts = try XCTUnwrap(wc.model.worktreePaletteProvider?.facts)
    let request = try deletion("feature", in: facts)
    var reloaded = false
    let onChange = facts.onChange
    facts.onChange = { change in
      onChange(change)
      if case .git(true) = change { reloaded = true }
    }
    let token = palette.clean.beginRun([request])
    palette.onCleanExecute([request], token)
    let nextToken = palette.clean.beginRun([request])

    pumpMain(until: { reloaded }, timeout: 30)
    XCTAssertFalse(FileManager.default.fileExists(atPath: request.path))
    XCTAssertTrue(palette.clean.runToken === nextToken)
    XCTAssertEqual(palette.clean.run?.states, [.pending])
    XCTAssertEqual(palette.clean.phase, .deleting)
    wc.dismissPalette()
  }
}
