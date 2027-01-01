import OrbeTestSupport
import XCTest

@testable import Orbe

extension GitMarkedWorktreeTests {
  private func hasBranch(_ name: String, in fixture: TempGitRepo) -> Bool {
    fixture.git(["rev-parse", "--verify", "--quiet", "refs/heads/\(name)"]).isSuccess
  }

  private func settings(of branch: String, in fixture: TempGitRepo) -> [String] {
    fixture.git(["config", "--get-regexp", "^branch\\.\(branch)\\."]).stdoutText
      .split(separator: "\n").map(String.init)
  }

  private func isRegistered(_ path: String, in fixture: TempGitRepo) -> Bool {
    fixture.git(["worktree", "list", "--porcelain"]).stdoutText.contains(path)
  }

  private func failAfterCheckout(in fixture: TempGitRepo) throws {
    let hook = fixture.root + "/.git/hooks/post-checkout"
    try fixture.write(".git/hooks/post-checkout", "#!/bin/sh\necho why >&2\nexit 4\n")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
  }

  @MainActor
  func testAnExistingBranchIsCheckedOutAndKeptWhenTheCreationFails() throws {
    let fixture = try TempGitRepo()
    let repo = try fixture.open()
    XCTAssertTrue(fixture.git(["branch", "topic"]).isSuccess)
    let new = GitMarkedWorktree(
      path: fixture.root + "-wt", branch: "topic", source: .existing, mainWorktree: fixture.root,
      mark: mark)
    XCTAssertNil(try gitResult { repo.addWorktree(new, completion: $0) })
    XCTAssertTrue(mark.isOn(folder: new.path))
    XCTAssertEqual(GitWorktreeRoot.branch(at: new.path), "topic")
    XCTAssertEqual(
      try gitResult {
        repo.discardWorktree(path: new.path, mark: mark, gitHasWritten: true, completion: $0)
      }, .discarded)

    try failAfterCheckout(in: fixture)
    XCTAssertEqual(
      try gitResult { repo.addWorktree(new, completion: $0) },
      .failed(.hook("post-checkout", status: 4, output: "why")))
    guard case .kept(.foreign) = try gitResult({ repo.discardBranch(of: new, completion: $0) })
    else { return XCTFail("既にあるブランチを、自分のものとして扱った") }
    XCTAssertTrue(hasBranch("topic", in: fixture))
    XCTAssertFalse(FileManager.default.fileExists(atPath: new.path))
    XCTAssertFalse(isRegistered(new.path, in: fixture))
  }

  @MainActor
  func testATrackingBranchIsDiscardedWithItsSettings() throws {
    let fixture = try TempGitRepo()
    fixture.addOrigin()
    let repo = try fixture.open()
    let tip = try XCTUnwrap(
      try gitResult { repo.commit(of: "refs/remotes/origin/main", completion: $0) })
    let new = GitMarkedWorktree(
      path: fixture.root + "-wt", branch: "topic",
      source: .new(
        commit: tip, upstream: GitRemoteBranchRef(remote: "origin", branch: "main")),
      mainWorktree: fixture.root, mark: mark)
    XCTAssertNil(try gitResult { repo.addWorktree(new, completion: $0) })
    XCTAssertEqual(
      settings(of: "topic", in: fixture),
      ["branch.topic.remote origin", "branch.topic.merge refs/heads/main"])
    guard case .kept(.checkedOut) = try gitResult({ repo.discardBranch(of: new, completion: $0) })
    else { return XCTFail("使用中のブランチを消した") }
    XCTAssertEqual(settings(of: "topic", in: fixture).count, 2)

    XCTAssertEqual(
      try gitResult {
        repo.discardWorktree(path: new.path, mark: mark, gitHasWritten: true, completion: $0)
      }, .discarded)
    guard case .deleted = try gitResult({ repo.discardBranch(of: new, completion: $0) }) else {
      return XCTFail("作ったブランチが残った")
    }
    XCTAssertFalse(hasBranch("topic", in: fixture))
    XCTAssertEqual(settings(of: "topic", in: fixture), [])
  }

  @MainActor
  func testARegisteredDestinationIsRefusedBeforeAnythingIsMade() throws {
    let fixture = try TempGitRepo()
    let repo = try fixture.open()
    let lost = fixture.addWorktree("lost", branch: "lost")
    try FileManager.default.removeItem(atPath: lost)
    XCTAssertTrue(fixture.git(["branch", "topic"]).isSuccess)
    let sources: [(String, GitMarkedWorktree.BranchSource)] = [
      ("topic", .existing), ("made", .new(commit: "main", upstream: nil)),
    ]
    for (branch, source) in sources {
      let new = GitMarkedWorktree(
        path: lost, branch: branch, source: source, mainWorktree: fixture.root, mark: mark)
      XCTAssertEqual(
        try gitResult { repo.addWorktree(new, completion: $0) },
        .failed(.worktreePathOccupied(path: lost, branch: "lost")))
      XCTAssertTrue(isRegistered(lost, in: fixture), branch)
      XCTAssertFalse(FileManager.default.fileExists(atPath: lost), branch)
    }
    XCTAssertTrue(hasBranch("topic", in: fixture))
    XCTAssertFalse(hasBranch("made", in: fixture))
  }
}
