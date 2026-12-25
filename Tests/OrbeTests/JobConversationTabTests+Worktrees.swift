import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 専用の git worktree（作業場）で動くジョブの会話を、タブで開いたとき。
///
/// 壊れると何が起きるか: 開いている会話の足元から、作業場が消える。会話が、作業場ではないフォルダで続く。
/// 会話のタブを開いていないのに、作業場が残り続ける。
extension JobConversationTabTests {
  private typealias Support = HarnessEngineTestSupport

  /// 開いたまま実行が終わると、必ず消す設定でも作業場を残し、同じ場所で会話を続けられる。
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

  /// 再起動の後の、まだ選んでいないタブも、開いているタブと同じに扱う。
  func testADormantTabKeepsTheWorktreeOfItsConversation() throws {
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
    _ = wc.openTab(workspaceIndex: wc.activeWorkspace, cwd: folder)
    let tab = try XCTUnwrap(
      wc.restoreDormantHarnessTab(
        cwd: folder, conversationId: conversation, intoWorkspaceAt: wc.activeWorkspace)
    ).tab

    try runner.release(last)

    try assertKept(settledWorktree(of: id))
    XCTAssertEqual(tab.harnessBody?.isDormant, true)
  }

  /// 実行が終わる前にタブを閉じると、作業場は消える。その会話を後から開くと、CLI を起動せずに、履歴と続けられない理由を見せる。
  /// フォルダが戻れば続けられる。
  func testAConversationOfARemovedWorktreeIsReadableAndContinuesOnceItReturns() throws {
    let gate = try CommandGate()
    let id = try startInWorktree([
      JobRunnerTests.agent("a", "!permission first"),
      JobRunnerTests.shell("wait", gate.wait, ["dependsOn": ["a"]]),
    ])
    wc.openConversation(of: try XCTUnwrap(awaitJobPill().jobNotice))
    let tab = try XCTUnwrap(wc.visibleTab)
    try allow(in: XCTUnwrap(tab.harnessBody))
    pumpMain(
      until: { runner.runs[id]?.steps["wait"]?.status == .running }, timeout: 20, "前のステップが終わらない")

    wc.closeTab(tab, origin: .gesture)
    try gate.open()

    let worktree = try settledWorktree(of: id)
    XCTAssertEqual(worktree.state, .removed, worktree.note ?? "")
    XCTAssertFalse(FileManager.default.fileExists(atPath: worktree.path))
    let reopened = try XCTUnwrap(wc.openFirst(of: runner.conversationsToOpen(of: id))?.tab)
    let body = try XCTUnwrap(reopened.harnessBody)
    let stream = try XCTUnwrap(body.hostView.streamModel)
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
    wc.retryHarnessConnect(for: reopened)

    XCTAssertEqual(try tabHub(of: body).cwd, worktree.path)
    XCTAssertNil(stream.displayedBanner)
    XCTAssertTrue(stream.canCompose)
  }

  /// ワークスペースのフォルダをリポジトリにして、`steps` を、必ず消す設定の作業場で動かす。
  private func startInWorktree(_ steps: [JobFields]) throws -> UUID {
    folder = try TempGitRepo().root
    return try start(JobRunnerTests.location("removeAlways"), steps: steps)
  }

  private func worktree(of run: UUID) throws -> JobWorktree {
    try XCTUnwrap(runner.store.worktree(of: run), "作業場の記録が無い")
  }

  /// 実行が終わり、作業場の片付けが済むまで待って返す。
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
