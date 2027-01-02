import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitWorktreeOperationTests: OrbeTestCase {
  private var dir: URL!
  private var repo: GitRepo!

  override func setUpWithError() throws {
    dir = TestScratch.caseDir
      .appendingPathComponent("orbe-op-repo-\(UUID().uuidString)")
    try TempGitRepo.place(at: dir)
    repo = try open()
  }

  func testStatusCountsSplitTrackedAndUntracked() throws {
    let path = try addWorktree("wt", branch: "feat/wt")
    XCTAssertEqual(try statusCounts(path), GitWorktreeStatusCounts(modified: 0, untracked: 0))

    try write(path, "a.txt", "dirty")
    try write(path, "memo.txt", "note")
    try write(path, "memo2.txt", "note")

    XCTAssertEqual(try statusCounts(path), GitWorktreeStatusCounts(modified: 1, untracked: 2))
  }

  func testConflictedRebaseKeepsTheBranchWhileHeadIsDetached() throws {
    let path = try addWorktree("wt", branch: "feat/conflict")
    try makeDivergingCommits(at: path)
    let tip = gitIn(path, ["rev-parse", "HEAD"]).stdoutText.trimmingCharacters(in: .newlines)
    for backend in ["--merge", "--apply"] {
      XCTAssertFalse(gitIn(path, ["rebase", backend, "main"]).isSuccess, backend)
      XCTAssertEqual(GitWorktreeOperationProbe.detect(worktreeAt: path), .inProgress(.rebase))
      let worktree = try linkedWorktree()
      XCTAssertEqual(worktree.branch, "feat/conflict", backend)
      XCTAssertNil(worktree.checkedOutBranch, backend)
      XCTAssertNotEqual(worktree.head, tip, backend)
      let branches = try gitResult { repo.localBranches(completion: $0) }
      XCTAssertEqual(branches.first { $0.name == "feat/conflict" }?.oid, tip, backend)
      if backend == "--merge" {
        XCTAssertTrue(gitIn(path, ["rebase", "--abort"]).isSuccess)
      }
    }

    try FileManager.default.removeItem(atPath: path)
    XCTAssertTrue(git(["update-ref", "-d", "refs/heads/feat/conflict"]).isSuccess)
    let lost = try linkedWorktree()
    XCTAssertTrue(lost.isPrunable)
    XCTAssertEqual(lost.branchState, .inProgress("feat/conflict"))
    XCTAssertNil(lost.checkedOutBranch)
  }

  func testDetachedRebaseAndAmDoNotClaimABranch() throws {
    let path = try addWorktree("wt", branch: "topic")
    try makeDivergingCommits(at: path)
    XCTAssertTrue(gitIn(path, ["checkout", "-q", "--detach"]).isSuccess)
    XCTAssertFalse(gitIn(path, ["rebase", "--merge", "main"]).isSuccess)
    XCTAssertEqual(GitWorktreeOperationProbe.detect(worktreeAt: path), .inProgress(.rebase))
    XCTAssertNil(try linkedWorktree().branch)
    XCTAssertTrue(gitIn(path, ["rebase", "--abort"]).isSuccess)

    let patch = git(["format-patch", "-1", "--stdout", "main"])
    XCTAssertTrue(patch.isSuccess)
    let gitDir = try XCTUnwrap(GitWorktreeOperationProbe.gitDir(worktreeAt: path))
    for branch in [nil, "topic"] as [String?] {
      if let branch { XCTAssertTrue(gitIn(path, ["checkout", "-q", branch]).isSuccess) }
      let applied = GitRunner.shared.runSync(["am"], cwd: path, stdin: patch.stdout)
      XCTAssertFalse(applied.isSuccess)
      XCTAssertTrue(FileManager.default.fileExists(atPath: gitDir + "/rebase-apply/applying"))
      let worktree = try linkedWorktree()
      XCTAssertEqual(worktree.branch, branch)
      XCTAssertEqual(worktree.checkedOutBranch, branch)
      XCTAssertTrue(gitIn(path, ["am", "--abort"]).isSuccess)
    }
  }

  func testBisectResolvesOnlyStartingBranchesAcrossWorktrees() throws {
    for name in ["middle", "last"] {
      XCTAssertTrue(git(["commit", "-q", "--allow-empty", "-m", name]).isSuccess)
    }
    let linked = try addWorktree("linked", branch: "topic")
    let detached = try addWorktree("detached", branch: "other")
    XCTAssertTrue(gitIn(detached, ["checkout", "-q", "--detach"]).isSuccess)
    XCTAssertTrue(git(["pack-refs", "--all"]).isSuccess)
    for path in [dir.path, linked, detached] {
      XCTAssertTrue(gitIn(path, ["bisect", "start", "HEAD", "HEAD~2"]).isSuccess, path)
      XCTAssertNil(GitWorktreeRoot.branch(at: path), path)
    }
    try FileManager.default.removeItem(atPath: linked)

    let worktrees = try gitResult { repo.worktrees(completion: $0) }
    XCTAssertEqual(worktrees.count, 3)
    XCTAssertEqual(worktrees.first(where: \.isMain)?.branchState, .inProgress("main"))
    XCTAssertEqual(worktrees.first(where: \.isPrunable)?.branchState, .inProgress("topic"))
    let other = try XCTUnwrap(worktrees.first { !$0.isMain && !$0.isPrunable })
    XCTAssertNil(other.branch)
    XCTAssertTrue(worktrees.allSatisfy { $0.checkedOutBranch == nil })

    XCTAssertTrue(git(["update-ref", "-d", "refs/heads/topic"]).isSuccess)
    XCTAssertTrue(git(["tag", "topic", "main"]).isSuccess)
    let remaining = try gitResult { repo.worktrees(completion: $0) }
    XCTAssertNil(try XCTUnwrap(remaining.first(where: \.isPrunable)).branch)
    XCTAssertEqual(remaining.first(where: \.isMain)?.branch, "main")
  }

  func testSeparateMainGitDirSuppliesTheBisectBranch() throws {
    let separate = dir.path + "-git"
    XCTAssertTrue(git(["init", "-q", "--separate-git-dir=\(separate)"]).isSuccess)
    repo = try open()
    for name in ["middle", "last"] {
      XCTAssertTrue(git(["commit", "-q", "--allow-empty", "-m", name]).isSuccess)
    }
    XCTAssertTrue(git(["bisect", "start", "HEAD", "HEAD~2"]).isSuccess)
    let listed = try gitResult { repo.worktrees(completion: $0) }
    let main = try XCTUnwrap(listed.first(where: \.isMain))
    XCTAssertEqual(main.branchState, .inProgress("main"))
    XCTAssertNil(main.checkedOutBranch)
  }

  func testLockedMissingWorktreeUsesItsRelativeRegistration() throws {
    let path = dir.appendingPathComponent("locked").path
    XCTAssertTrue(
      git(["worktree", "add", "-q", "--relative-paths", "-b", "topic", path]).isSuccess)
    try makeDivergingCommits(at: path)
    XCTAssertFalse(gitIn(path, ["rebase", "main"]).isSuccess)
    XCTAssertTrue(git(["worktree", "lock", "--reason", "volume", path]).isSuccess)
    try FileManager.default.removeItem(atPath: path)

    let locked = try linkedWorktree()
    XCTAssertEqual(locked.lockReason, "volume")
    XCTAssertFalse(locked.isPrunable)
    XCTAssertEqual(locked.branchState, .inProgress("topic"))
    try TempGitRepo.place(at: URL(fileURLWithPath: path))
    XCTAssertEqual(try linkedWorktree().branchState, .inProgress("topic"))
  }

  func testARepositoryOpenedThroughALinkFindsItsRelativeRegistrations() throws {
    let path = dir.path + "-linked"
    XCTAssertTrue(
      git(["worktree", "add", "-q", "--relative-paths", "-b", "topic", path]).isSuccess)
    try makeDivergingCommits(at: path)
    XCTAssertFalse(gitIn(path, ["rebase", "main"]).isSuccess)
    let link = URL(fileURLWithPath: dir.path + "-links/repo")
    try FileManager.default.createDirectory(
      at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
    repo = try gitResult { GitRepo.open(cwd: link.path, completion: $0) }.repo

    let worktree = try linkedWorktree()
    XCTAssertEqual(worktree.branchState, .inProgress("topic"))
    XCTAssertEqual(
      try gitResult { repo.linkedWorktreeOperations(at: [worktree.path], completion: $0) },
      [worktree.path: .inProgress(.rebase)])
  }

  func testAmbiguousRegistrationDoesNotSupplyABranch() throws {
    let path = try addWorktree("linked", branch: "topic")
    try makeDivergingCommits(at: path)
    XCTAssertFalse(gitIn(path, ["rebase", "main"]).isSuccess)
    let gitDir = try XCTUnwrap(GitWorktreeOperationProbe.gitDir(worktreeAt: path))
    try FileManager.default.copyItem(atPath: gitDir, toPath: gitDir + "-duplicate")
    let worktrees = try gitResult { repo.worktrees(completion: $0) }
    let linked = worktrees.filter { !$0.isMain }
    XCTAssertEqual(linked.count, 2)
    XCTAssertTrue(linked.allSatisfy { $0.branch == nil })
  }

  private func linkedWorktree() throws -> GitWorktree {
    let worktrees = try gitResult { repo.worktrees(completion: $0) }
    return try XCTUnwrap(worktrees.first { !$0.isMain })
  }

  func testRebaseStoppedWithCleanStatusIsStillDetected() throws {
    let path = try addWorktree("wt", branch: "feat/rebase")
    try write(path, "b.txt", "1")
    XCTAssertTrue(gitIn(path, ["add", "-A"]).isSuccess)
    XCTAssertTrue(gitIn(path, ["commit", "-qm", "c1"]).isSuccess)
    XCTAssertFalse(gitIn(path, ["rebase", "--exec", "false", "main"]).isSuccess)

    XCTAssertEqual(
      try statusCounts(path), GitWorktreeStatusCounts(modified: 0, untracked: 0),
      "前提: 停止していても status は空＝status ベースの関門だけなら通ってしまう")
    XCTAssertEqual(
      GitWorktreeOperationProbe.detect(worktreeAt: path), .inProgress(.rebase),
      "gitdir を読めば停止中だと分かる")
  }

  func testStoppedMergeIsDetectedAsMerge() throws {
    let path = try addWorktree("wt", branch: "feat/merge")
    try makeDivergingCommits(at: path)
    XCTAssertFalse(gitIn(path, ["merge", "main"]).isSuccess, "前提: コンフリクトで停止する")

    XCTAssertEqual(GitWorktreeOperationProbe.detect(worktreeAt: path), .inProgress(.merge))
  }

  func testQuietWorktreeReportsNoOperation() throws {
    let path = try addWorktree("wt", branch: "feat/quiet")
    XCTAssertEqual(GitWorktreeOperationProbe.detect(worktreeAt: path), .none)
  }

  func testGitDirResolvesForBothLayouts() throws {
    let path = try addWorktree("wt", branch: "feat/layout")
    XCTAssertEqual(
      GitWorktreeOperationProbe.gitDir(worktreeAt: path),
      ((repo.commonDir as NSString).appendingPathComponent("worktrees/wt") as NSString)
        .standardizingPath,
      "リンク worktree は `.git` ファイルの gitdir: 行が指す先")
    XCTAssertEqual(
      GitWorktreeOperationProbe.gitDir(worktreeAt: dir.path),
      (dir.path as NSString).appendingPathComponent(".git"),
      "本体 worktree は `.git` ディレクトリそのもの")
    XCTAssertEqual(
      GitWorktreeOperationProbe.detect(worktreeAt: dir.appendingPathComponent("nowhere").path),
      .unknown, "読めなければ「判定できなかった」")
  }

  @discardableResult
  private func git(_ args: [String]) -> GitRunner.Output {
    GitRunner.shared.runSync(args, cwd: dir.path)
  }

  @discardableResult
  private func gitIn(_ cwd: String, _ args: [String]) -> GitRunner.Output {
    GitRunner.shared.runSync(args, cwd: cwd)
  }

  private func write(_ cwd: String, _ name: String, _ text: String) throws {
    try text.write(
      toFile: (cwd as NSString).appendingPathComponent(name), atomically: true, encoding: .utf8)
  }

  private func addWorktree(_ name: String, branch: String) throws -> String {
    let path = dir.appendingPathComponent(name).path
    XCTAssertTrue(git(["worktree", "add", "-q", path, "-b", branch]).isSuccess)
    return path
  }

  private func makeDivergingCommits(at path: String) throws {
    try write(path, "a.txt", "theirs")
    XCTAssertTrue(gitIn(path, ["add", "-A"]).isSuccess)
    XCTAssertTrue(gitIn(path, ["commit", "-qm", "theirs"]).isSuccess)
    try write(dir.path, "a.txt", "ours")
    XCTAssertTrue(git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "ours"]).isSuccess)
  }

  private func statusCounts(_ path: String) throws -> GitWorktreeStatusCounts? {
    var counts: GitWorktreeStatusCounts?
    let done = expectation(description: "worktreeStatusCounts")
    repo.worktreeStatusCounts(at: path) {
      counts = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return counts
  }

  private func open() throws -> GitRepo {
    var opened: GitRepo?
    let done = expectation(description: "GitRepo.open")
    GitRepo.open(cwd: dir.path) {
      opened = $0.repo
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return try XCTUnwrap(opened)
  }
}
