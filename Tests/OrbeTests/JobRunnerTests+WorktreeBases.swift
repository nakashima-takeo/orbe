import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  func testDefaultBaseUsesOriginOverSameNamedLocalBranch() throws {
    let repo = try openRepository()
    let bare = repo.addOrigin()
    XCTAssertTrue(
      repo.git(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main"]).isSuccess)
    XCTAssertTrue(repo.git(["checkout", "-q", "-b", "origin/main"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "--allow-empty", "-qm", "local"]).isSuccess)
    let localTip = repo.head()
    try repo.advanceOrigin(writing: "a.txt", "remote\n")
    let remoteTip = repo.git(["rev-parse", "refs/heads/main"], in: bare).stdoutText
      .trimmingCharacters(in: .newlines)
    XCTAssertNotEqual(localTip, remoteTip)

    try register(
      "default-base", Self.location("removeAlways", base: nil),
      steps: [Self.shell("a", "git rev-parse HEAD")])
    let defaultRun = try start("default-base")
    XCTAssertNil(try settledWorktree(of: defaultRun).note)
    XCTAssertEqual(try stored(defaultRun).result("a")?.output, remoteTip)

    try register(
      "explicit-base", Self.location("removeAlways", base: "origin/main"),
      steps: [Self.shell("a", "git rev-parse HEAD")])
    let explicitRun = try start("explicit-base")
    XCTAssertNil(try settledWorktree(of: explicitRun).note)
    XCTAssertEqual(try stored(explicitRun).result("a")?.output, localTip)
  }

  func testDefaultBaseFetchesOriginWhenBranchPrefixMatchesAnotherRemote() throws {
    let repo = try openRepository()
    let bare = repo.addOrigin()
    XCTAssertTrue(repo.git(["config", "remote.origin/team.url", bare]).isSuccess)
    XCTAssertTrue(
      repo.git(["config", "remote.origin/team.fetch", "+refs/heads/*:refs/remotes/origin/team/*"])
        .isSuccess)
    XCTAssertTrue(repo.git(["update-ref", "refs/remotes/origin/team/main", "main"]).isSuccess)
    XCTAssertTrue(
      repo.git([
        "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/team/main",
      ]).isSuccess)
    try repo.advanceOrigin(writing: "a.txt", "team\n", onto: "team/main")
    try register(
      "default-base", Self.location("removeAlways", base: nil),
      steps: [Self.shell("a", "cat a.txt")])
    let defaultRun = try start("default-base")
    XCTAssertNil(try settledWorktree(of: defaultRun).note)
    XCTAssertEqual(try stored(defaultRun).result("a")?.output, "team")

    try register(
      "explicit-base", Self.location("removeAlways", base: "origin/team/main"),
      steps: [Self.shell("a", "cat a.txt")])
    let explicitRun = try start("explicit-base")
    XCTAssertNil(try settledWorktree(of: explicitRun).note)
    XCTAssertEqual(try stored(explicitRun).result("a")?.output, "one")
  }

  func testSlashedCombiningAndHEADSuffixRemoteBasesAreFetchedFirst() throws {
    let repo = try openRepository()
    let bare = repo.addOrigin()
    XCTAssertTrue(repo.git(["remote", "add", "team/fork", bare]).isSuccess)
    try pushToBare(repo, bare: bare, branch: "release/HEAD", file: "v.txt", text: "head-1\n")
    XCTAssertTrue(repo.git(["fetch", "-q", "team/fork"]).isSuccess)
    try pushToBare(repo, bare: bare, branch: "release/HEAD", file: "v.txt", text: "head-2\n")

    try register(
      "slashed", Self.location("removeAlways", base: "team/fork/release/HEAD"),
      steps: [Self.shell("a", "cat v.txt")])
    let slashedRun = try start("slashed")
    XCTAssertNil(try settledWorktree(of: slashedRun).note)
    XCTAssertEqual(try stored(slashedRun).result("a")?.output, "head-2")

    try pushToBare(repo, bare: bare, branch: "\u{0301}feat", file: "c.txt", text: "comb-1\n")
    try register(
      "combining", Self.location("removeAlways", base: "origin/\u{0301}feat"),
      steps: [Self.shell("a", "cat c.txt")])
    let combiningRun = try start("combining")
    XCTAssertNil(try settledWorktree(of: combiningRun).note)
    XCTAssertEqual(try stored(combiningRun).result("a")?.output, "comb-1")

    XCTAssertTrue(repo.git(["fetch", "-q", "origin"]).isSuccess)
    XCTAssertTrue(
      repo.git([
        "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/release/HEAD",
      ]).isSuccess)
    try pushToBare(repo, bare: bare, branch: "release/HEAD", file: "v.txt", text: "head-3\n")
    try register(
      "default-head", Self.location("removeAlways", base: nil),
      steps: [Self.shell("a", "cat v.txt")])
    let defaultRun = try start("default-head")
    XCTAssertNil(try settledWorktree(of: defaultRun).note)
    XCTAssertEqual(try stored(defaultRun).result("a")?.output, "head-3")
  }

  private func pushToBare(
    _ repo: TempGitRepo, bare: String, branch: String, file: String, text: String
  ) throws {
    let clone = repo.dir.path + "-push-\(UUID().uuidString)"
    XCTAssertTrue(repo.git(["clone", "-q", bare, clone]).isSuccess)
    XCTAssertTrue(repo.git(["config", "user.email", "o@example.com"], in: clone).isSuccess)
    XCTAssertTrue(repo.git(["config", "user.name", "o"], in: clone).isSuccess)
    let remoteRef = "refs/remotes/origin/\(branch)"
    if repo.git(["rev-parse", "--verify", "-q", remoteRef], in: clone).isSuccess {
      XCTAssertTrue(repo.git(["checkout", "-q", "-B", branch, remoteRef], in: clone).isSuccess)
    } else {
      XCTAssertTrue(repo.git(["checkout", "-q", "-b", branch], in: clone).isSuccess)
    }
    try repo.write(file, text, in: clone)
    XCTAssertTrue(repo.git(["add", "-A"], in: clone).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", text], in: clone).isSuccess)
    XCTAssertTrue(
      repo.git(["push", "-q", "origin", "HEAD:refs/heads/\(branch)"], in: clone).isSuccess)
  }
}
