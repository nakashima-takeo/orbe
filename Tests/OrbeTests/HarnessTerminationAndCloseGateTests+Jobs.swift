import AppKit
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessTerminationAndCloseGateTests {
  func testRemovingAWorkspaceWithJobsAsksFirst() throws {
    for jobs in [
      HarnessCloseGate.WorkspaceJobs(running: 1), HarnessCloseGate.WorkspaceJobs(registered: 1),
    ] {
      let wc = try restoreWorkspaces(
        ["kept", "target"].map {
          WorkspaceState(name: $0, rootPath: repo.root, activeTab: 0, tabs: [])
        })
      defer { wc.session.finalizeHarnessForTermination() }
      let index = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "target" })
      let target = wc.workspaces[index].id
      var removed: [UUID] = []
      wc.session.onWorkspaceRemoved = { removed.append($0) }
      wc.session.jobsToConfirm = { $0 == target ? jobs : HarnessCloseGate.WorkspaceJobs() }

      wc.closeWorkspace(index)
      wc.window.endSheet(
        try XCTUnwrap(wc.window.attachedSheet, "\(jobs)"), returnCode: .alertSecondButtonReturn)
      XCTAssertEqual(removed, [], "取り消すと、ジョブを消さない: \(jobs)")

      wc.closeWorkspace(index)
      wc.window.endSheet(
        try XCTUnwrap(wc.window.attachedSheet, "\(jobs)"), returnCode: .alertFirstButtonReturn)
      XCTAssertEqual(removed, [target], "\(jobs)")
    }
  }

  func testRemovingAWorkspaceRightAfterLaunchWaitsUntilItsJobsAreKnown() throws {
    let wc = try restoreWorkspaces(
      ["target", "kept"].map {
        WorkspaceState(name: $0, rootPath: repo.root, activeTab: 0, tabs: [])
      }, active: 1)
    defer { wc.session.finalizeHarnessForTermination() }
    let index = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "target" })
    let target = wc.workspaces[index].id
    let before = launchJobRunner(wc)
    var isRegistered = false
    before.whenReady {
      isRegistered =
        (try? before.setJob(JobStoreTests.define("job"), in: target, basedOn: nil)) != nil
    }
    pumpMain(until: { isRegistered }, "前提: ジョブを登録できている")
    before.close()
    wc.showWorkspacePalette()
    nextTurn()
    let runner = launchJobRunner(wc)
    defer { runner.close() }
    wc.session.connectJobs(runner)

    XCTAssertEqual(runner.phase, .preparing, "前提: ジョブの数がまだ分からない")
    try wc.requestWorkspaceCloseFromPalette("target")
    try wc.assertCloseSelected(for: "target")

    pumpMain(until: { wc.window.attachedSheet != nil }, "確認が出ない")
    try wc.assertCloseSelected(for: "target")
    XCTAssertEqual(runner.jobCount(in: target), 1, "確認するまで、ジョブを消さない")
    wc.window.endSheet(
      try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.workspaces.contains { $0.id == target })
    XCTAssertEqual(runner.jobCount(in: target), 0)
    try wc.assertActiveWorkspaceSelected()
  }

  func testConfirmingAnExternallyRemovedWorkspaceRefocusesTheListWithoutRemovingAnother() throws {
    let wc = try restoreWorkspaces(
      ["main", "target", "other"].map {
        WorkspaceState(name: $0, rootPath: repo.root, activeTab: 0, tabs: [])
      })
    defer { wc.session.finalizeHarnessForTermination() }
    let target = wc.workspaces[1].id
    wc.session.jobsToConfirm = { _ in .init(registered: 1) }
    wc.showWorkspacePalette()
    try wc.requestWorkspaceCloseFromPalette("target")
    let sheet = try XCTUnwrap(wc.window.attachedSheet)

    _ = try wc.session.controlRemoveWorkspace(workspaceId: target).get()
    nextTurn()
    let render = try XCTUnwrap(wc.model.workspacePalette?.render)
    XCTAssertNil(render.breadcrumb)
    wc.window.endSheet(sheet, returnCode: .alertFirstButtonReturn)

    try wc.assertWorkspacePaletteRefocused()
    XCTAssertTrue(render.fieldVisible)
    XCTAssertNil(render.breadcrumb)
    XCTAssertEqual(wc.regularWorkspaces.map(\.name), ["main", "other"])
  }

  func testAnAgentOfAJobIsConfirmedOnceAndStopsWithItsWorkspace() throws {
    try Support.stageBundledOrbeMcp()
    let wc = try restoreWorkspaces(
      ["kept", "target"].map {
        WorkspaceState(name: $0, rootPath: repo.root, activeTab: 0, tabs: [])
      })
    defer { wc.session.finalizeHarnessForTermination() }
    JobRunnerTests.useFakeCLIs(in: wc.harnessRuntime)
    let index = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "target" })
    let target = wc.workspaces[index].id
    let runner = launchJobRunner(wc)
    defer { runner.close() }
    wc.session.connectJobs(runner)
    pumpMain(until: { runner.phase == .ready }, "前提: ジョブを操作できる")
    _ = try runner.setJob(
      JobStoreTests.define("job", steps: [JobRunnerTests.agent("a", "!permission deploy")]),
      in: target, basedOn: nil)
    let run = try runner.start(JobKey(workspace: target, id: "job"), params: [:])
    pumpMain(
      until: { runner.runs[run]?.status == .waitingInput }, timeout: Support.timeout,
      "前提: AI が答えを待っている")
    let hub = try XCTUnwrap(wc.harnessHubRegistry.activeHubs.first)
    let process = try XCTUnwrap(hub.rootSession.connection).process.pid
    let isSaved = {
      (try? wc.harnessConversationStore.loadConversation(id: hub.conversationId)) != nil
    }
    pumpMain(until: isSaved, "前提: 会話が保存されている")

    let delegate = AppDelegate.failingOnConfirmation()
    var asked: [[HarnessCloseGate.BusyKind]] = []
    delegate.confirmBusy = { kinds, _ in
      asked.append(kinds)
      return false
    }
    for reason in [QuitReason.quit, .update] {
      XCTAssertEqual(
        delegate.handleShouldTerminate(for: reason, windowController: wc, jobRunner: runner),
        .terminateCancel)
    }
    XCTAssertEqual(asked, [[.job], [.job]])

    wc.closeWorkspace(index)
    wc.window.endSheet(
      try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertFirstButtonReturn)

    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(process), "CLI のプロセスが残っている")
    pumpMain(until: { !isSaved() }, timeout: Support.timeout, "会話の記録が残っている")
    XCTAssertFalse(wc.harnessHubRegistry.hasAnyLiveEntries)
  }

  func testQuittingKeepsTheTabOfAConversationAwaitingItsRun() throws {
    try Support.stageBundledOrbeMcp()
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
    ])
    defer { wc.session.finalizeHarnessForTermination() }
    JobRunnerTests.useFakeCLIs(in: wc.harnessRuntime)
    let runner = launchJobRunner(wc)
    defer { runner.close() }
    wc.session.connectJobs(runner)
    pumpMain(until: { runner.phase == .ready }, "前提: ジョブを操作できる")
    let gate = try CommandGate()
    _ = try runner.setJob(
      JobStoreTests.define(
        "job",
        steps: [
          JobRunnerTests.agent("a", "!say 1"),
          JobRunnerTests.shell("wait", gate.wait, ["dependsOn": ["a"]]),
        ]),
      in: wc.current.id, basedOn: nil)
    let run = try runner.start(JobKey(workspace: wc.current.id, id: "job"), params: [:])
    pumpMain(
      until: { runner.runs[run]?.steps["wait"]?.status == .running }, timeout: Support.timeout,
      "前提: 後のステップが動いている")
    let opened = try XCTUnwrap(wc.session.openFirst(of: runner.conversationsToOpen(of: run)))
    XCTAssertEqual(opened.tab.harnessBody?.isAwaitingJob, true, "前提: 実行の終わりを待っている")
    wc.session.select(0)
    XCTAssertFalse(wc.activeTab === opened.tab, "前提: 選んでいない")
    let delegate = AppDelegate.failingOnConfirmation()
    delegate.confirmBusy = { _, _ in true }
    delegate.replyToShouldTerminate = { _ in }

    XCTAssertEqual(
      delegate.handleShouldTerminate(for: .quit, windowController: wc, jobRunner: runner),
      .terminateLater)
    pumpMain(
      until: { delegate.terminationState == .readyToTerminate }, timeout: Support.timeout,
      "終了が確定しない")

    XCTAssertEqual(try runner.store.run(run)?.status, .cancelled, "前提: 終了で実行が終わった")
    XCTAssertTrue(wc.session.flushSave())
    XCTAssertEqual(
      try XCTUnwrap(WorkspacePersistence.load()).workspaces[0].tabs.compactMap(\.conversationId),
      [opened.conversation.id],
      "次の起動で、会話のタブが戻らない")
  }

  private func launchJobRunner(_ window: WindowController) -> JobRunner {
    JobRunner(
      extensionCatalog: { _ in nil }, workspaceFolder: { [repo] _ in repo?.root },
      windowUsage: { window.windowUsage() }, harness: JobConversations(window.harnessRuntime))
  }

  func testOneConfirmationExplainsEverythingThatWillBeInterrupted() {
    let kinds: [HarnessCloseGate.BusyKind] = [.terminal, .harness, .job]
    for language in [Language.ja, .en] {
      let quit = HarnessCloseGate.quitAlert(kinds, language: language).informativeText
      for kind in kinds {
        let alone = HarnessCloseGate.quitAlert([kind], language: language).informativeText
        XCTAssertTrue(quit.contains(alone), "\(kind): \(quit)")
      }
      func close(harnesses: Int = 0, running: Int = 0, registered: Int = 0) -> String {
        HarnessCloseGate.closeAlert(
          count: harnesses,
          jobs: HarnessCloseGate.WorkspaceJobs(running: running, registered: registered),
          scope: .workspace, language: language
        ).informativeText
      }
      let all = close(harnesses: 2, running: 1, registered: 37)
      for alone in [close(harnesses: 1), close(running: 1), close(registered: 37)] {
        XCTAssertTrue(all.contains(alone), all)
      }
      XCTAssertTrue(all.contains("37"), all)
    }
  }
}
