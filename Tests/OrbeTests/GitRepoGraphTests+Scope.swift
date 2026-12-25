import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension GitRepoGraphTests {
  private func unpushedCommits(_ git: GitRepo, limit: Int = 50) -> GitUnpushedCommits? {
    var result: GitUnpushedCommits?
    let done = expectation(description: "unpushedCommits")
    git.unpushedCommits(limit: limit) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  private func isInGraphScope(_ git: GitRepo, oid: String) -> Bool? {
    var result: Bool?
    let done = expectation(description: "isCommitInGraphScope")
    git.isCommitInGraphScope(oid) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  private func isInRange(
    _ git: GitRepo, oid: String, after base: String, upTo head: String
  ) -> Bool? {
    var result: Bool?
    let done = expectation(description: "isCommitInRange")
    git.isCommitInRange(oid, after: base, upTo: head) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  func testUnpushedCommitsIndependentOfGraphWindowAndLimits() throws {
    let git = try repo.open()
    commit("local-1")
    commit("local-2")
    let noRemoteExact = try XCTUnwrap(unpushedCommits(git, limit: 3))
    XCTAssertEqual(noRemoteExact.commits.map(\.subject), ["local-2", "local-1", "init"])
    XCTAssertFalse(noRemoteExact.hasMore, "ちょうど limit 件なら hasMore == false")
    let noRemoteTruncated = try XCTUnwrap(unpushedCommits(git, limit: 2))
    XCTAssertEqual(noRemoteTruncated.commits.map(\.subject), ["local-2", "local-1"])
    XCTAssertTrue(noRemoteTruncated.hasMore, "limit + 1 件以上あれば hasMore == true")

    repo.addOrigin()
    XCTAssertTrue(repo.git(["push", "-q"]).isSuccess)
    func commitAt(_ subject: String, epoch: Int) throws {
      let proc = Process()
      proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      proc.arguments = ["commit", "-q", "--allow-empty", "-m", subject]
      proc.currentDirectoryURL = repo.dir
      var env = ProcessInfo.processInfo.environment
      env["GIT_AUTHOR_DATE"] = "\(epoch) +0000"
      env["GIT_COMMITTER_DATE"] = "\(epoch) +0000"
      proc.environment = env
      try proc.run()
      proc.waitUntilExit()
      XCTAssertEqual(proc.terminationStatus, 0)
    }
    try commitAt("u1", epoch: 1_700_000_001)
    let u1 = repo.head()
    try commitAt("u2", epoch: 1_700_000_002)
    let u2 = repo.head()
    for i in 1...2 {
      try repo.advanceOrigin(writing: "r\(i).txt", "r\(i)\n")
    }
    XCTAssertTrue(repo.git(["fetch", "-q"]).isSuccess)

    let narrowGraph = try XCTUnwrap(graph(git, limit: 2))
    XCTAssertFalse(
      narrowGraph.commits.map(\.oid).contains(u1), "前提: グラフ窓 2 件は upstream 先行で u1 を含まない")
    XCTAssertFalse(
      narrowGraph.commits.map(\.oid).contains(u2), "前提: グラフ窓 2 件は upstream 先行で u2 を含まない")

    let unpushed = try XCTUnwrap(unpushedCommits(git, limit: 2))
    XCTAssertEqual(unpushed.commits.map(\.oid), [u2, u1])
    XCTAssertEqual(unpushed.commits.map(\.subject), ["u2", "u1"])
    XCTAssertFalse(unpushed.hasMore, "ちょうど limit 件の未 push は hasMore == false")

    let unpushedOne = try XCTUnwrap(unpushedCommits(git, limit: 1))
    XCTAssertEqual(unpushedOne.commits.map(\.oid), [u2])
    XCTAssertTrue(unpushedOne.hasMore, "未 push が limit 超なら hasMore == true")

    let fresh = try TempGitRepo(initialCommit: false)
    XCTAssertEqual(
      unpushedCommits(try fresh.open(), limit: 10),
      GitUnpushedCommits(commits: [], hasMore: false))

    let headFile = (git.gitDir as NSString).appendingPathComponent("HEAD")
    try Data("not-a-valid-head-entry\n".utf8).write(to: URL(fileURLWithPath: headFile))
    XCTAssertNil(unpushedCommits(git, limit: 10))
  }

  func testIsCommitInGraphScopeDistinguishesAncestorsUnreachableAndUnknown() throws {
    let git = try repo.open()
    let initial = repo.head()
    commit("dropped")
    let dropped = repo.head()
    XCTAssertTrue(repo.git(["reset", "-q", "--hard", initial]).isSuccess)

    XCTAssertEqual(isInGraphScope(git, oid: initial), true)
    XCTAssertEqual(isInGraphScope(git, oid: dropped), false)

    repo.addOrigin()
    try repo.advanceOrigin(writing: "up.txt", "up\n")
    XCTAssertTrue(repo.git(["fetch", "-q"]).isSuccess)
    let upstreamHead = repo.git(["rev-parse", "origin/main"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    commit("local-only")
    let localOnly = repo.head()

    XCTAssertEqual(isInGraphScope(git, oid: localOnly), true)
    XCTAssertEqual(isInGraphScope(git, oid: initial), true)
    XCTAssertEqual(isInGraphScope(git, oid: upstreamHead), true, "HEAD 外でも upstream の祖先なら true")
    XCTAssertEqual(isInGraphScope(git, oid: dropped), false, "HEAD にも upstream にも届かない実在コミットは false")

    XCTAssertNil(isInGraphScope(git, oid: String(repeating: "9", count: 40)))
  }

  func testIsCommitInRangeChecksBaseToHeadMembership() throws {
    let git = try repo.open()
    let beforeBase = repo.head()
    commit("base")
    let base = repo.head()

    XCTAssertTrue(repo.git(["switch", "-q", "-c", "side"]).isSuccess)
    commit("side-only")
    let sideOnly = repo.head()

    XCTAssertTrue(repo.git(["switch", "-q", "main"]).isSuccess)
    commit("pr-1")
    let pr1 = repo.head()
    commit("pr-2")
    let pr2 = repo.head()

    XCTAssertEqual(isInRange(git, oid: pr1, after: base, upTo: pr2), true)
    XCTAssertEqual(isInRange(git, oid: pr2, after: base, upTo: pr2), true)
    XCTAssertEqual(isInRange(git, oid: base, after: base, upTo: pr2), false, "base 自身は範囲外")
    XCTAssertEqual(isInRange(git, oid: beforeBase, after: base, upTo: pr2), false, "base 以前は範囲外")
    XCTAssertEqual(isInRange(git, oid: sideOnly, after: base, upTo: pr2), false, "別ブランチは範囲外")
    XCTAssertNil(isInRange(git, oid: String(repeating: "8", count: 40), after: base, upTo: pr2))
  }
}
