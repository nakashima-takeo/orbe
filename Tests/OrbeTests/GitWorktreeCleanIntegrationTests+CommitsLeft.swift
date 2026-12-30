import OrbeTestSupport
import XCTest

@testable import Orbe

extension GitWorktreeCleanIntegrationTests {
  func testAWorktreeWhoseSubmoduleIsNotPushedNeedsConfirmation() throws {
    let fixture = try TempGitRepo()
    try fixture.addSubmodule("lib")
    let bare = fixture.dir.path + "-origin.git"
    let wt = fixture.addWorktree("wt", branch: "topic")
    let lib = wt + "/lib"
    for (args, cwd) in [
      (["clone", "-q", "--bare", fixture.root, bare], fixture.root),
      (["remote", "add", "origin", bare], fixture.root),
      (["-c", "protocol.file.allow=always", "submodule", "update", "-q", "--init"], wt),
      (["config", "user.email", "t@example.com"], lib), (["config", "user.name", "t"], lib),
      (["commit", "-q", "--allow-empty", "-m", "sub"], lib),
      (["commit", "-qam", "super"], wt), (["push", "-qu", "origin", "topic"], wt),
      (["checkout", "-q", "main"], fixture.root), (["merge", "-q", "topic"], fixture.root),
      (["push", "-q", "origin", "main"], fixture.root), (["fetch", "-q"], fixture.root),
    ] { XCTAssertTrue(fixture.git(args, in: cwd).isSuccess, "\(args)") }
    let repo = try fixture.open()
    let merged = GitHubBranchPR(
      number: 7, headRefName: "topic", state: "MERGED", baseRefName: "main",
      headRepository: GitHubRepoName(nameWithOwner: "o/r"))
    let row = { try self.linkedRow(in: repo, branchPRStates: ["topic": .loaded([merged])]) }
    for isLost in [false, true] {
      if isLost { try FileManager.default.removeItem(atPath: wt) }
      let row = try row()
      XCTAssertEqual(row.vocabulary.contains(.prunable), isLost)
      XCTAssertEqual(row.group, .caution)
      XCTAssertEqual(row.chips, [.submoduleCommits(1), .mergedPR(7, base: "main")])
      XCTAssertEqual(row.lossNotes, [.submoduleCommits(1)])
      XCTAssertEqual(row.submoduleCommits, 1)
    }
    let gitDir = fixture.root + "/.git/worktrees/wt/modules/lib"
    XCTAssertTrue(
      fixture.git([
        "--git-dir=\(gitDir)", "--work-tree=\(gitDir)", "push", "-q", "origin",
        "HEAD:refs/heads/kept",
      ]).isSuccess)
    let pushed = try row()
    XCTAssertEqual(pushed.group, .safe)
    XCTAssertEqual(pushed.chips, [.prunable, .mergedPR(7, base: "main")])
  }

  func testCommitsMadeOnADetachedWorktreeAreNamedInItsRow() throws {
    let wt = dir.appendingPathComponent("wt-detached").path
    for args in [
      ["worktree", "add", "-q", "--detach", wt],
      ["-C", wt, "commit", "-q", "--allow-empty", "-m", "x"],
    ] {
      XCTAssertTrue(git(args).isSuccess, "\(args)")
    }
    var row = try linkedRow(in: repo)
    XCTAssertEqual(row.vocabulary, [.ownCommits(1)])
    XCTAssertEqual(row.unreferencedCommits, 1)
    try FileManager.default.removeItem(atPath: wt)
    row = try linkedRow(in: repo)
    XCTAssertEqual(row.group, .caution)
    XCTAssertEqual(row.vocabulary, [.prunable, .ownCommits(1)])
    XCTAssertEqual(row.lossNotes, [.ownCommits(1)])
    XCTAssertEqual(row.unreferencedCommits, 1)
  }

  func testLostRebaseRequiresConfirmationEvenWhenTheBranchIsOnOrigin() throws {
    let path = dir.appendingPathComponent("wt").path
    XCTAssertTrue(git(["worktree", "add", "-q", "-b", "topic", path]).isSuccess)
    try "topic".write(toFile: path + "/a.txt", atomically: true, encoding: .utf8)
    XCTAssertTrue(git(["-C", path, "commit", "-qam", "topic"]).isSuccess)
    try addOrigin(pushing: ["topic"])
    try write("a.txt", "base")
    XCTAssertTrue(git(["commit", "-qam", "base"]).isSuccess)
    XCTAssertFalse(git(["-C", path, "rebase", "main"]).isSuccess)
    try FileManager.default.removeItem(atPath: path)

    let row = try linkedRow(in: repo, branchPRStates: ["topic": .loaded([])])
    XCTAssertEqual(row.branch, "topic")
    XCTAssertTrue(row.canDeleteBranch)
    XCTAssertEqual(row.unreferencedCommits, 0)
    XCTAssertEqual(row.group, .caution)
    XCTAssertTrue(row.vocabulary.contains(.inProgress(.rebase)))
    XCTAssertTrue(row.vocabulary.contains(.prunable))
    XCTAssertTrue(row.vocabulary.contains(.onRemote))
    XCTAssertFalse(row.vocabulary.contains(.unverified))
  }

  private func linkedRow(
    in repo: GitRepo, branchPRStates: [String: BranchPRState] = [:]
  ) throws -> CleanRow {
    let worktrees = try gitResult { repo.worktrees(completion: $0) }
    let worktree = try XCTUnwrap(worktrees.first { !$0.isMain })
    let branches = try gitResult { repo.localBranches(completion: $0) }
    let probes = try gitResult {
      WorktreeCleanProber(repo: repo, defaultBranch: "main")
        .probe(worktrees: worktrees, occupancies: [], completion: $0)
    }
    let status = try gitResult { repo.worktreeStatusCounts(at: worktree.path, completion: $0) }
    let rows = WorktreeCleanClassifier.rows(
      .init(
        worktrees: worktrees, localBranches: branches, branchPRStates: branchPRStates,
        probes: [
          worktree.path: WorktreeCleanProbe(
            status: status, try XCTUnwrap(probes[worktree.path]))
        ]))
    return try XCTUnwrap(rows.first { $0.id == worktree.path })
  }
}
