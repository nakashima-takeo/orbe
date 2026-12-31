import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobConversationTabTests {
  private typealias Support = HarnessEngineTestSupport

  func testAConversationLeftOpenKeepsItsWorktree() throws {
    let id = try startInWorktree([
      JobRunnerTests.agent("a", "!permission first"),
      JobRunnerTests.agent("b", "!session-info", ["continueFrom": "a", "dependsOn": ["a"]]),
    ])
    wc.openConversation(of: try XCTUnwrap(awaitJobPill().jobNotice))
    let tab = try XCTUnwrap(wc.visibleTab)
    let body = try XCTUnwrap(tab.harnessBody)
    let path = try worktree(of: id).path
    XCTAssertEqual(tab.cwd, path)
    XCTAssertEqual(Set(wc.session.foldersUsedByJobs?() ?? []), [path], "ジョブの作業場が、使用中にならない")

    try allow(in: body)
    let hub = try tabHub(of: body)

    try assertKept(settledWorktree(of: id))
    guard case .object(let session) = try stored(id).result("b")?.json else {
      return XCTFail("会話の情報が無い")
    }
    XCTAssertEqual(session["cwd"], .string(path))
    XCTAssertEqual(hub.cwd, path)
    let outcomes = Support.outcomeCount(in: hub)
    hub.submitHuman("!say 続き")
    Support.waitForOutcomes(in: hub, atLeast: outcomes + 1)
  }

  func testADormantTabWithADraftKeepsTheWorktreeOfItsConversation() throws {
    let id = try startInWorktree([
      JobRunnerTests.agent("a", "!say 1"),
      JobRunnerTests.agent("b", "!say 2", ["continueFrom": "a", "dependsOn": ["a"]]),
    ])
    let last = StepAddress(run: id, step: "b")
    try runner.hold(last)
    pumpMain(
      until: { runner.runs[id]?.steps["a"]?.status == .succeeded && runner.isIdle }, timeout: 20,
      "前のステップが終わらない")
    let conversation = try XCTUnwrap(runner.conversationsToOpen(of: id).first).id
    wc.harnessConversationStore.scheduleComposerDraftSave(
      "書きかけ", scope: .conversation(conversation))
    _ = wc.session.openTab(workspaceIndex: wc.activeWorkspace, cwd: folder)
    let tab = try XCTUnwrap(
      wc.session.restoreDormantHarnessTab(
        cwd: folder, conversationId: conversation, intoWorkspaceAt: wc.activeWorkspace)
    ).tab

    try runner.release(last)

    try assertKept(settledWorktree(of: id))
    XCTAssertEqual(tab.harnessBody?.isDormant, true)
  }

  func testAConversationOfARemovedWorktreeIsReadableAndContinuesOnceItReturns() throws {
    let id = try startInWorktree([
      JobRunnerTests.agent("a", "!permission first"),
      JobRunnerTests.shell("b", "true", ["dependsOn": ["a"]]),
    ])
    let last = StepAddress(run: id, step: "b")
    try runner.hold(last)
    let conversation = try XCTUnwrap(awaitJobPill().jobNotice?.wait?.conversation)
    let tab = try XCTUnwrap(wc.store.tab(forHarnessConversationId: conversation))
    try allow(in: XCTUnwrap(tab.harnessBody))
    pumpMain(
      until: { runner.runs[id]?.steps["a"]?.status == .succeeded && runner.isIdle }, timeout: 20,
      "前のステップが終わらない")

    _ = try runner.forceSucceed(last)

    XCTAssertFalse(wc.store.containsHarnessConversation(conversation), "終わった実行のタブが残る")
    let worktree = try settledWorktree(of: id)
    XCTAssertEqual(worktree.state, .removed, worktree.note ?? "")
    XCTAssertFalse(FileManager.default.fileExists(atPath: worktree.path))
    let reopened = try XCTUnwrap(wc.session.openFirst(of: runner.conversationsToOpen(of: id))?.tab)
    let body = try XCTUnwrap(reopened.harnessBody)
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    pumpMain(until: { body.connectFailure != nil }, timeout: 20, "続けられないことが分からない")
    XCTAssertEqual(
      stream.displayedBanner,
      HarnessStreamBanner(
        tone: .neutral, isConnecting: false,
        message: .formatString(
          .harnessBannerSavedFolderMissing,
          HarnessSettingsContext.abbreviateHomePath(worktree.path)),
        primaryAction: .reconnect, secondaryActions: []))
    XCTAssertFalse(stream.displayedItems.isEmpty, "履歴は読める")
    XCTAssertFalse(stream.canCompose)

    try FileManager.default.createDirectory(
      atPath: worktree.path, withIntermediateDirectories: true)
    try Support.trust(worktree.path, in: wc.harnessConfigStore)
    wc.session.retryHarnessConnect(for: reopened)

    XCTAssertEqual(try tabHub(of: body).cwd, worktree.path)
    XCTAssertNil(stream.displayedBanner)
    XCTAssertTrue(stream.canCompose)
  }

  private func startInWorktree(_ steps: [JobFields]) throws -> UUID {
    folder = try TempGitRepo().root
    return try start(JobRunnerTests.location("removeAlways"), steps: steps)
  }

  private func worktree(of run: UUID) throws -> JobWorktree {
    try XCTUnwrap(runner.store.worktree(of: run), "作業場の記録が無い")
  }

  func testMovingAWorkspaceRunsItsWatchCommandsThereAtOnce() throws {
    let workspace = wc.current.id
    let watch: JobFields = [
      "id": "w", "kind": "watchCommand", "shell": "true", "intervalSeconds": 3600,
      "on": "outputChanged",
    ]
    _ = try runner.setJob(
      JobStoreTests.define(
        "job", ["triggers": [watch]], steps: [JobRunnerTests.shell("a", "true")]),
      in: workspace, basedOn: nil)
    let trigger = TriggerAddress(job: JobKey(workspace: workspace, id: "job"), trigger: "w")
    let checked = { [unowned self] in runner.eventTriggers[trigger]?.state.lastCheck?.folder }
    pumpMain(until: { checked() != nil }, "前提: 登録した直後に動く")

    let moved = TestScratch.caseDir.appendingPathComponent("moved")
    try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
    folder = moved.path
    wc.session.setWorkspaceDir(wc.activeWorkspace, to: folder)

    pumpMain(until: { checked() == folder }, "新しいフォルダで動かない")
  }

  private func settledWorktree(of run: UUID) throws -> JobWorktree {
    try awaitRun(run)
    pumpMain(
      until: { (try? runner.store.worktree(of: run))?.state.isSettled == true }, timeout: 20,
      "作業場の片付けが済まない")
    XCTAssertEqual(try stored(run).status, .succeeded)
    return try worktree(of: run)
  }

  private func stored(_ run: UUID) throws -> JobRun {
    try XCTUnwrap(runner.store.run(run)).run.get()
  }

  private func assertKept(
    _ worktree: JobWorktree, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(worktree.state, .kept, file: file, line: line)
    XCTAssertEqual(worktree.note, "a tab is open in it: \(worktree.path)", file: file, line: line)
    XCTAssertEqual(
      GitWorktreeCondition(ofWorktreeAt: worktree.path), .intact, file: file, line: line)
  }
}
