import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class RootFilesRemoteTests: OrbeTestCase {
  var repo: TempGitRepo!

  override func setUpWithError() throws {
    repo = try TempGitRepo()
  }

  private func finish(
    _ files: RootFiles, _ start: (@escaping (GitWriteFailure?) -> Void) -> RootFiles.Write,
    file: StaticString = #filePath, line: UInt = #line
  ) -> WriteOutcome {
    let outcome = WriteOutcome(files)
    _ = start(outcome.receive)
    pumpMain(until: { outcome.finished }, timeout: 20, "書き込みの完了", file: file, line: line)
    return outcome
  }

  private func commit(_ path: String, _ text: String) throws {
    try repo.write(path, text)
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "local \(path)"]).isSuccess)
  }

  func testPushingABranchWithoutUpstreamPublishesItToOrigin() throws {
    let bare = repo.addOrigin()
    XCTAssertTrue(repo.git(["checkout", "-q", "-b", "feat"]).isSuccess)
    try commit("f.txt", String(repeating: "payload\n", count: 1000))
    let files = repo.files()
    var progress: [String] = []

    let pushed = finish(files) { files.push(onProgress: { progress.append($0) }, completion: $0) }
    XCTAssertNil(pushed.failure)
    XCTAssertEqual(
      pushed.statusAtCompletion?.branch?.upstream,
      GitStatus.Upstream(name: "origin/feat", divergence: GitStatus.Divergence(ahead: 0, behind: 0))
    )
    XCTAssertEqual(
      repo.git(["rev-parse", "refs/heads/feat"], in: bare).stdoutText, repo.head() + "\n")
    XCTAssertTrue(progress.contains { $0.contains("objects") }, "進捗の行: \(progress)")
  }

  func testPushingABranchWithoutUpstreamFollowsThePushDefault() throws {
    let origin = repo.addOrigin()
    let fork = repo.dir.path + "-fork.git"
    XCTAssertTrue(repo.git(["init", "-q", "--bare", fork]).isSuccess)
    XCTAssertTrue(repo.git(["remote", "add", "fork", fork]).isSuccess)
    XCTAssertTrue(repo.git(["config", "remote.pushDefault", "fork"]).isSuccess)
    XCTAssertTrue(repo.git(["checkout", "-q", "-b", "feat"]).isSuccess)
    try commit("f.txt", "f\n")
    let files = repo.files()

    let pushed = finish(files) { files.push(onProgress: { _ in }, completion: $0) }
    XCTAssertNil(pushed.failure)
    XCTAssertEqual(pushed.statusAtCompletion?.branch?.upstream?.name, "fork/feat")
    XCTAssertEqual(
      repo.git(["rev-parse", "refs/heads/feat"], in: fork).stdoutText, repo.head() + "\n")
    XCTAssertFalse(
      repo.git(["rev-parse", "--verify", "-q", "refs/heads/feat"], in: origin).isSuccess,
      "origin へは出ない")
  }

  func testPushingToAnAdvancedRemoteIsRejected() throws {
    repo.addOrigin()
    try commit("b.txt", "b\n")
    let files = repo.files()
    XCTAssertNil(finish(files) { files.push(onProgress: { _ in }, completion: $0) }.failure)

    try repo.advanceOrigin(writing: "o.txt", "o\n")
    try commit("c.txt", "c\n")
    XCTAssertEqual(
      finish(files) { files.push(onProgress: { _ in }, completion: $0) }.failure, .pushRejected)

    XCTAssertNil(finish(files) { files.fetch(onProgress: { _ in }, completion: $0) }.failure)
    XCTAssertEqual(
      finish(files) { files.push(onProgress: { _ in }, completion: $0) }.failure, .pushRejected)
  }

  func testAPushDeclinedByTheServerKeepsItsReason() throws {
    let bare = repo.addOrigin()
    try repo.write(
      "hooks/pre-receive", "#!/bin/sh\necho 'protected branch' >&2\nexit 1\n", in: bare)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: bare + "/hooks/pre-receive")
    try commit("b.txt", "b\n")
    let files = repo.files()

    let pushed = finish(files) { files.push(onProgress: { _ in }, completion: $0) }
    guard case .remoteRefused(let reason) = pushed.failure else {
      return XCTFail("「断られた」の失敗: \(String(describing: pushed.failure))")
    }
    XCTAssertTrue(reason.contains("pre-receive hook declined"), reason)
  }

  func testARejectionThatPullingCannotFixKeepsItsReason() throws {
    repo.addOrigin()
    XCTAssertTrue(repo.git(["tag", "v1"]).isSuccess)
    XCTAssertTrue(repo.git(["push", "-q", "origin", "v1"]).isSuccess)
    try commit("b.txt", "b\n")
    XCTAssertTrue(repo.git(["tag", "-f", "v1"]).isSuccess)
    try repo.advanceOrigin(writing: "o.txt", "o\n")
    for refspec in ["refs/heads/main:refs/heads/main", "refs/tags/*:refs/tags/*"] {
      XCTAssertTrue(repo.git(["config", "--add", "remote.origin.push", refspec]).isSuccess)
    }
    let files = repo.files()

    let pushed = finish(files) { files.push(onProgress: { _ in }, completion: $0) }
    guard case .remoteRefused(let reason) = pushed.failure else {
      return XCTFail("「断られた」の失敗: \(String(describing: pushed.failure))")
    }
    XCTAssertTrue(reason.contains("already exists"), reason)
  }

  func testFetchCountsTheRemoteAndPullBringsItIn() throws {
    repo.addOrigin()
    try repo.advanceOrigin(writing: "o.txt", "o\n")
    let files = repo.files()
    var progress: [String] = []

    let fetched = finish(files) { files.fetch(onProgress: { progress.append($0) }, completion: $0) }
    XCTAssertNil(fetched.failure)
    XCTAssertEqual(
      fetched.statusAtCompletion?.branch?.upstream?.divergence,
      GitStatus.Divergence(ahead: 0, behind: 1))
    XCTAssertFalse(progress.isEmpty, "進捗の行が届く")

    let pulled = finish(files) { files.pull(onProgress: { _ in }, completion: $0) }
    XCTAssertNil(pulled.failure)
    XCTAssertEqual(
      pulled.statusAtCompletion?.branch?.upstream?.divergence,
      GitStatus.Divergence(ahead: 0, behind: 0))
    XCTAssertEqual(try String(contentsOfFile: repo.root + "/o.txt", encoding: .utf8), "o\n")
  }

  func testAnUnattendedFetchLeavesFetchHeadAlone() throws {
    repo.addOrigin()
    try repo.advanceOrigin(writing: "o.txt", "o\n", onto: "pr")
    XCTAssertTrue(repo.git(["fetch", "-q", "origin", "pr"]).isSuccess)
    let fetchHead = repo.root + "/.git/FETCH_HEAD"
    let before = try String(contentsOfFile: fetchHead, encoding: .utf8)
    let modified = try FileManager.default.attributesOfItem(atPath: fetchHead)[.modificationDate]
    try repo.advanceOrigin(writing: "m.txt", "m\n")
    let files = repo.files()

    let unattended = finish(files) {
      files.fetch(attended: false, onProgress: { _ in }, completion: $0)
    }
    XCTAssertNil(unattended.failure)
    XCTAssertEqual(unattended.statusAtCompletion?.branch?.upstream?.divergence?.behind, 1)
    XCTAssertEqual(try String(contentsOfFile: fetchHead, encoding: .utf8), before)
    XCTAssertEqual(
      try FileManager.default.attributesOfItem(atPath: fetchHead)[.modificationDate] as? Date,
      modified as? Date)

    XCTAssertNil(finish(files) { files.fetch(onProgress: { _ in }, completion: $0) }.failure)
    XCTAssertNotEqual(try String(contentsOfFile: fetchHead, encoding: .utf8), before)
  }

  func testAPullQueuedBehindOneStoppedDuringItsPreconditionsStillRuns() throws {
    repo.addOrigin()
    try repo.advanceOrigin(writing: "o.txt", "o\n")
    let files = repo.files()
    let stopped = WriteOutcome()
    let queued = WriteOutcome()

    let write = files.pull(onProgress: { _ in }, completion: stopped.receive)
    files.pull(onProgress: { _ in }, completion: queued.receive)
    write.cancel()

    pumpMain(until: { stopped.finished && queued.finished }, timeout: 20, "どちらも返る")
    XCTAssertEqual(stopped.failure, .cancelled)
    XCTAssertNil(queued.failure)
    XCTAssertEqual(try String(contentsOfFile: repo.root + "/o.txt", encoding: .utf8), "o\n")
  }

  func testAPullStoppedByAConflictIsClassified() throws {
    repo.addOrigin()
    XCTAssertTrue(repo.git(["config", "pull.rebase", "false"]).isSuccess)
    try repo.advanceOrigin(writing: "a.txt", "theirs\n")
    try commit("a.txt", "mine\n")
    let files = repo.files()

    XCTAssertEqual(
      finish(files) { files.pull(onProgress: { _ in }, completion: $0) }.failure,
      .conflicted(.merge))
  }

  func testMissingPreconditionsAreClassifiedUpFront() throws {
    let files = repo.files()
    XCTAssertEqual(
      finish(files) { files.pull(onProgress: { _ in }, completion: $0) }.failure, .noUpstream)
    XCTAssertEqual(
      finish(files) { files.push(onProgress: { _ in }, completion: $0) }.failure,
      .noPushDestination)

    XCTAssertTrue(repo.git(["checkout", "-q", "--detach"]).isSuccess)
    XCTAssertEqual(
      finish(files) { files.push(onProgress: { _ in }, completion: $0) }.failure, .detached)
    XCTAssertEqual(
      finish(files) { files.pull(onProgress: { _ in }, completion: $0) }.failure, .detached)
    XCTAssertTrue(repo.git(["checkout", "-q", "main"]).isSuccess)

    repo.addOrigin()
    XCTAssertTrue(repo.git(["checkout", "-q", "-b", "side"]).isSuccess)
    try commit("a.txt", "side\n")
    XCTAssertTrue(repo.git(["checkout", "-q", "main"]).isSuccess)
    try commit("a.txt", "main\n")
    XCTAssertFalse(repo.git(["merge", "-q", "side"]).isSuccess, "前提: merge が競合で止まる")
    XCTAssertEqual(
      finish(files) { files.pull(onProgress: { _ in }, completion: $0) }.failure,
      .operationInProgress(.merge))

    XCTAssertTrue(repo.git(["merge", "--abort"]).isSuccess)
    XCTAssertFalse(repo.git(["rebase", "side"]).isSuccess, "前提: rebase が競合で止まる")
    XCTAssertEqual(
      finish(files) { files.pull(onProgress: { _ in }, completion: $0) }.failure,
      .operationInProgress(.rebase))
  }

  func testPullingABranchWhoseUpstreamIsGoneIsClassifiedUpFront() throws {
    repo.addOrigin()
    XCTAssertTrue(repo.git(["checkout", "-q", "-b", "feat"]).isSuccess)
    XCTAssertTrue(repo.git(["push", "-q", "-u", "origin", "feat"]).isSuccess)
    XCTAssertTrue(repo.git(["push", "-q", "origin", "--delete", "feat"]).isSuccess)
    let files = repo.files()

    XCTAssertEqual(
      finish(files) { files.pull(onProgress: { _ in }, completion: $0) }.failure,
      .upstreamGone("origin/feat"))
  }
}
