import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SessionControllerStartSourcesTests {
  func installHook(_ body: String) throws {
    let hook = try script("hooks/post-checkout", body)
    repo.git(["config", "core.hooksPath", (hook as NSString).deletingLastPathComponent])
  }

  private func pathFromGit(_ path: String) throws -> String {
    String(cString: try XCTUnwrap(realpath(path, nil)))
  }

  private func assertNothingWasMade(
    _ branch: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let path = destination(branch)
    XCTAssertFalse(FileManager.default.fileExists(atPath: path), file: file, line: line)
    XCTAssertEqual(worktreeCount, 1, file: file, line: line)
    XCTAssertEqual(revision("refs/heads/\(branch)"), "", file: file, line: line)
    XCTAssertEqual(
      repo.git(["config", "--get-regexp", "^branch\\.\(branch)\\."]).stdoutText, "", file: file,
      line: line)
    XCTAssertEqual(session.workspaces[0].tabs.map(\.id), [1, 2], file: file, line: line)
  }

  func testAFailedHookRemovesWhatWasMadeAndNamesWhatCouldNotBeRemoved() throws {
    try installHook("echo why >&2\nexit 4")
    let reply = try startConversation(from: "remote:origin/feat")
    XCTAssertEqual(
      reply,
      StartConversationReply(
        outcome: .failed, message: "post-checkout フックが終了コード 4 で失敗しました: why"))
    assertNothingWasMade("feat")

    repo.git(["branch", "topic"])
    XCTAssertEqual(try startConversation(from: "branch:topic"), reply)
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination("topic")))
    XCTAssertNotEqual(revision("refs/heads/topic"), "", "既にあるブランチは消さない")

    try installHook("git commit -q --allow-empty -m x\nchmod u-w .\necho why >&2\nexit 4")
    defer { _ = chmod(destination("pr-head"), 0o755) }
    let left = try startConversation(from: "remote:origin/pr-head")
    let path = try pathFromGit(destination("pr-head")) as NSString
    XCTAssertEqual(
      left.message,
      "post-checkout フックが終了コード 4 で失敗しました: why\n"
        + "作成した worktree を削除できませんでした: \(path.abbreviatingWithTildeInPath)\n"
        + "作成したブランチを削除できませんでした: pr-head")
  }

  func testAFolderAtTheDestinationIsKept() throws {
    let path = destination("feat")
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    let reply = try startConversation(from: "remote:origin/feat")
    XCTAssertEqual(
      reply,
      StartConversationReply(outcome: .failed, message: "\(try pathFromGit(path)): File exists"))
    XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    XCTAssertEqual(revision("refs/heads/feat"), "")
  }

  func testWhatWasMadeIsRemovedWhenTheWorkspaceIsClosedMeanwhile() throws {
    try installHook(waitingAtGate)
    let run = try beginConversation(from: "remote:origin/feat")
    pumpMain(until: { hasReachedGate }, timeout: 20, "作成が始まらない")
    _ = try session.controlRemoveWorkspace(workspaceId: ids.main).get()
    FileManager.default.createFile(atPath: gate, contents: nil)
    pumpMain(until: { run.reply != nil }, timeout: 20, "結果が返らない")
    XCTAssertEqual(
      run.reply,
      StartConversationReply(outcome: .failed, message: "workspace が閉じられました。"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination("feat")))
    XCTAssertEqual(worktreeCount, 1)
    XCTAssertEqual(revision("refs/heads/feat"), "")
  }

  func testQuittingStopsTheCreationAndSavesTheFailure() throws {
    try installHook(waitingAtGate)
    let run = try beginConversation(from: "remote:origin/feat")
    pumpMain(until: { hasReachedGate }, timeout: 20, "作成が始まらない")
    try assertQuittingSavesTheFailure(of: run)
    assertNothingWasMade("feat")
  }

  func testQuittingDoesNotWaitForAStartThatHasMadeNothing() throws {
    try holdFetches()
    let run = try beginConversation(from: "new")
    pumpMain(until: { hasReachedGate }, timeout: 20, "fetch が始まらない")
    try assertQuittingSavesTheFailure(of: run)
    XCTAssertEqual(worktreeCount, 1)
    XCTAssertNil(session.cancelWorktreeStarts(), "終わった開始は待たない")
  }

  private func assertQuittingSavesTheFailure(
    of run: StartRun, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let delegate = AppDelegate.failingOnConfirmation()
    var savedBeforeQuitting: [StartConversationReply]?
    delegate.replyToShouldTerminate = { _ in savedBeforeQuitting = run.saved }
    XCTAssertEqual(
      delegate.handleShouldTerminate(windowController: windowController), .terminateLater,
      file: file, line: line)
    pumpMain(until: { savedBeforeQuitting != nil }, "終わらない", file: file, line: line)
    let failure = StartConversationReply(outcome: .failed, message: "Orbe は終了処理中です。")
    XCTAssertEqual(savedBeforeQuitting, [failure], file: file, line: line)
    pumpMain(until: { run.reply != nil }, "結果が返らない", file: file, line: line)
    XCTAssertEqual(run.reply, failure, file: file, line: line)
  }

  func testTheWorktreeIsKeptOnceItsTabIsOpenEvenWhenTheAgentEnds() throws {
    let run = try beginConversation(from: "remote:origin/feat")
    pumpMain(until: { !run.saved.isEmpty }, timeout: 20, "タブが開かない")
    let tabId = try XCTUnwrap(run.saved.first?.tabId)
    tabTerminals.made.last { $0.tabId == tabId }?.onEvent?(.closeRequested)
    pumpMain(until: { run.reply != nil }, "結果が返らない")
    XCTAssertEqual(run.reply?.outcome, .failed)
    XCTAssertEqual(run.reply?.tabId, tabId)
    XCTAssertEqual(GitWorktreeRoot.branch(at: destination("feat")), "feat")
  }

  func testAWorktreeWhoseHookIsRunningIsNotListedOrUsedByAnotherStart() throws {
    try installHook(waitingAtGate)
    let first = try beginConversation(from: "remote:origin/feat")
    pumpMain(until: { hasReachedGate }, timeout: 20, "作成が始まらない")
    XCTAssertEqual(
      try sources().branches.items.map(\.id), ["branch:main", "remote:origin/pr-head"])
    let path = try pathFromGit(destination("feat")) as NSString
    XCTAssertEqual(
      try startConversation(from: "remote:origin/feat"),
      StartConversationReply(
        outcome: .failed,
        message: "worktree（\(path.abbreviatingWithTildeInPath)）を作成または削除しています。"
          + "終わってから、もう一度始めてください。"))
    FileManager.default.createFile(atPath: gate, contents: nil)
    XCTAssertEqual(try finish(first).outcome, .started)
  }

  func testAWorktreeThatIsStillBeingCreatedIsNotUsedOrRemoved() throws {
    let path = try pathFromGit(addWorktree("half"))
    try markAsBeingCreated(path)
    let reply = try startConversation(from: "branch:half")
    XCTAssertEqual(
      reply,
      StartConversationReply(
        outcome: .failed,
        message: "worktree（\((path as NSString).abbreviatingWithTildeInPath)）の作成が完了していないため、"
          + "始められません。Mac で確認してください。"))
    XCTAssertEqual(worktreeCount, 2)
    XCTAssertTrue(FileManager.default.fileExists(atPath: path))
  }
}
