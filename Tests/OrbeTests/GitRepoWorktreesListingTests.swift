import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitRepoWorktreesListingTests: OrbeTestCase {
  private var dir: URL!
  private var root: String!
  private var repo: GitRepo!

  override func setUpWithError() throws {
    let created = TestScratch.caseDir
      .appendingPathComponent("orbe-listing-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: created, withIntermediateDirectories: true)
    dir = URL(fileURLWithPath: String(cString: realpath(created.path, nil)))
    root = dir.appendingPathComponent("repo").path
    try TempGitRepo.place(at: URL(fileURLWithPath: root))
    repo = try open()
  }

  func testWorktreePathsContainingPipeOrNewlineAreReadWhole() throws {
    let piped = try addWorktree("wt|pipe", branch: "piped")
    let broken = try addWorktree("wt\nnewline", branch: "broken")

    let worktrees = try listWorktrees()

    XCTAssertEqual(
      Set(worktrees.map { "\($0.path) → \($0.branch ?? "-")" }),
      [
        "\(root!) → main", "\(piped) → piped", "\(broken) → broken",
      ])
  }

  func testWorktreeAddAcceptsPathStartingWithDash() throws {
    let failure = try collect {
      repo.addWorktree(
        path: "-topic", base: "main", newBranch: GitNewBranch(name: "topic", tracksBase: false),
        mainWorktree: root, completion: $0)
    }

    XCTAssertNil(failure)
    let worktree = try XCTUnwrap(try listWorktrees().first { $0.branch == "topic" })
    XCTAssertEqual(worktree.path, "\(root!)/-topic")
  }

  func testWorktreeAddRejectsBranchStartingWithDashWithoutRenamingMain() throws {
    let before = try listWorktrees()
    let failure = try collect {
      repo.addWorktree(
        path: dir.appendingPathComponent("topic").path, base: "refs/heads/main",
        newBranch: GitNewBranch(name: "-m", tracksBase: false), mainWorktree: root, completion: $0)
    }

    XCTAssertEqual(failure, .reason("invalid branch name: -m"))
    XCTAssertEqual(try listLocalBranches().map(\.name), ["main"])
    XCTAssertEqual(try listWorktrees(), before)
  }

  func testBranchCheckedOutUnderPathContainingPipeKeepsItsOwnUpstreamAndTrack() throws {
    XCTAssertTrue(
      git(["remote", "add", "origin", dir.appendingPathComponent("origin.git").path]).isSuccess)
    XCTAssertTrue(git(["update-ref", "refs/remotes/origin/side", "main"]).isSuccess)
    let path = try addWorktree("wt|side", branch: "side")
    XCTAssertTrue(gitIn(path, ["branch", "-q", "--set-upstream-to=origin/side"]).isSuccess)
    try commit("b", in: path)

    let side = try XCTUnwrap(try listLocalBranches().first { $0.name == "side" })

    XCTAssertEqual(
      side.upstream,
      GitUpstream(
        short: "origin/side", ref: "refs/remotes/origin/side", remote: "origin",
        remoteRef: "refs/heads/side", track: .counts(ahead: 1, behind: 0)))
  }

  func testRemoteBranchAuthorContainingPipeIsShownWhole() throws {
    XCTAssertTrue(
      git(["remote", "add", "origin", dir.appendingPathComponent("origin.git").path]).isSuccess)
    XCTAssertTrue(git(["config", "user.name", "Taro|Yamada"]).isSuccess)
    try commit("b", in: root)
    XCTAssertTrue(git(["update-ref", "refs/remotes/origin/feat", "HEAD"]).isSuccess)

    let feat = try XCTUnwrap(try listRemoteBranches().first { $0.name == "origin/feat" })

    XCTAssertTrue(
      feat.relativeDate.hasPrefix("Taro|Yamada · "), "author 名全体 · 相対日時: \(feat.relativeDate)")
  }

  func testRemoteBranchesSurviveAuthorWithInvalidUTF8AndTrailingCarriageReturn() throws {
    XCTAssertTrue(
      git(["remote", "add", "origin", dir.appendingPathComponent("origin.git").path]).isSuccess)
    let tree = git(["rev-parse", "HEAD^{tree}"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let newer = try writeCommit(
      tree: tree, author: Data("evil".utf8) + [0xE9, 0x0D], date: 1_700_000_000)
    let older = try writeCommit(tree: tree, author: Data("t".utf8), date: 1_600_000_000)
    XCTAssertTrue(git(["update-ref", "refs/remotes/origin/newer", newer]).isSuccess)
    XCTAssertTrue(git(["update-ref", "refs/remotes/origin/older", older]).isSuccess)

    let branches = try listRemoteBranches()

    XCTAssertEqual(branches.map(\.name), ["origin/newer", "origin/older"])
    let first = try XCTUnwrap(branches.first)
    XCTAssertTrue(
      first.relativeDate.hasPrefix("evil\u{FFFD}\r · "), "author 名全体 · 相対日時: \(first.relativeDate)")
  }

  func testRemotesAreReadAsExpandedFetchURLs() throws {
    XCTAssertTrue(git(["remote", "add", "origin", "gh:me/r"]).isSuccess)
    XCTAssertTrue(git(["config", "url.https://github.com/.insteadOf", "gh:"]).isSuccess)
    XCTAssertTrue(
      git(["remote", "set-url", "--push", "origin", "git@github.com:elsewhere/x.git"]).isSuccess)
    XCTAssertTrue(git(["remote", "add", "team/me", "git@github.com:me/r2.git"]).isSuccess)

    let remotes = try collect { repo.remotes(completion: $0) }

    XCTAssertEqual(
      remotes,
      ["origin": "https://github.com/me/r", "team/me": "git@github.com:me/r2.git"])
  }

  func testRemotesOfAPartialCloneAreRead() throws {
    XCTAssertTrue(git(["config", "uploadpack.allowFilter", "true"]).isSuccess)
    let partial = dir.appendingPathComponent("partial").path
    XCTAssertTrue(
      gitIn(dir.path, ["clone", "-q", "--filter=blob:none", "file://\(root!)", partial]).isSuccess)
    XCTAssertTrue(
      gitIn(partial, ["remote", "set-url", "origin", "https://github.com/me/r.git"]).isSuccess)
    XCTAssertTrue(
      gitIn(partial, ["remote", "-v"]).stdoutText.contains("(fetch) [blob:none]"),
      "前提: 表示の fetch 行に部分クローンのフィルタ名が付く")
    let opened: GitRepo? = try collect { GitRepo.open(cwd: partial, completion: $0) }
    let partialRepo = try XCTUnwrap(opened)

    let remotes = try collect { partialRepo.remotes(completion: $0) }

    XCTAssertEqual(remotes, ["origin": "https://github.com/me/r.git"])
  }

  func testRepositoryWithoutRemotesReadsAsEmpty() throws {
    let remotes = try collect { repo.remotes(completion: $0) }

    XCTAssertEqual(remotes, [:])
  }

  func testRemoteBranchesSplitSlashedRemotesKeepNestedHEADAndExcludeNoise() throws {
    XCTAssertTrue(
      git(["remote", "add", "origin", dir.appendingPathComponent("origin.git").path]).isSuccess)
    XCTAssertTrue(
      git(["remote", "add", "team/upstream", dir.appendingPathComponent("team.git").path])
        .isSuccess)
    for ref in [
      "refs/remotes/origin/main", "refs/remotes/origin/feat/HEAD",
      "refs/remotes/team/upstream/release/HEAD", "refs/remotes/team/upstream/feat",
      "refs/remotes/orphan/feat",
    ] {
      XCTAssertTrue(git(["update-ref", ref, "HEAD"]).isSuccess, ref)
    }
    XCTAssertTrue(
      git(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main"]).isSuccess)
    XCTAssertTrue(
      git(["symbolic-ref", "refs/remotes/origin/alias", "refs/remotes/origin/main"]).isSuccess)
    XCTAssertTrue(
      git(["update-ref", "--no-deref", "refs/remotes/team/upstream/HEAD", "HEAD"]).isSuccess)

    let refs = Set(try listRemoteBranches().map(\.ref))

    XCTAssertEqual(
      refs,
      [
        GitRemoteBranchRef(remote: "origin", branch: "main"),
        GitRemoteBranchRef(remote: "origin", branch: "feat/HEAD"),
        GitRemoteBranchRef(remote: "team/upstream", branch: "release/HEAD"),
        GitRemoteBranchRef(remote: "team/upstream", branch: "feat"),
      ])
  }

  func testRemoteBranchesSurviveARemoteWithoutAURL() throws {
    XCTAssertTrue(
      git(["remote", "add", "team/upstream", dir.appendingPathComponent("team.git").path])
        .isSuccess)
    let config = TestScratch.caseDir.appendingPathComponent("global-\(UUID().uuidString)").path
    try "[remote \"broken\"]\n\tprune = true\n".write(
      toFile: config, atomically: true, encoding: .utf8)
    TestEnvironment.set(["GIT_CONFIG_GLOBAL": config])
    XCTAssertTrue(git(["update-ref", "refs/remotes/team/upstream/feat", "HEAD"]).isSuccess)

    let remotes: [String: String]? = try collect { repo.remotes(completion: $0) }
    XCTAssertNil(remotes, "前提: URL の無い remote があると URL 辞書は読めない")
    XCTAssertEqual(
      try listRemoteBranches().map(\.ref),
      [GitRemoteBranchRef(remote: "team/upstream", branch: "feat")])
  }

  func testDefaultBranchReadsFullOriginHEADRefIncludingHEADSuffixAndCombiningMarks() throws {
    XCTAssertEqual(try collect { repo.defaultBranch(completion: $0) }, "main")
    XCTAssertTrue(
      git(["remote", "add", "origin", dir.appendingPathComponent("origin.git").path]).isSuccess)
    XCTAssertTrue(git(["update-ref", "refs/remotes/origin/feat/HEAD", "HEAD"]).isSuccess)
    XCTAssertTrue(
      git(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/feat/HEAD"]).isSuccess)
    XCTAssertEqual(
      git(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]).stdoutText
        .trimmingCharacters(in: .whitespacesAndNewlines),
      "origin/feat", "前提: git の --short は末尾の /HEAD を削る")
    XCTAssertEqual(try collect { repo.defaultBranch(completion: $0) }, "origin/feat/HEAD")

    XCTAssertTrue(git(["update-ref", "refs/remotes/origin/\u{0301}main", "HEAD"]).isSuccess)
    XCTAssertTrue(
      git(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/\u{0301}main"])
        .isSuccess)
    XCTAssertEqual(try collect { repo.defaultBranch(completion: $0) }, "origin/\u{0301}main")

    XCTAssertTrue(
      git(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/other/main"]).isSuccess)
    XCTAssertEqual(try collect { repo.defaultBranch(completion: $0) }, "main")
  }

  func testDefaultBranchPreservesTrailingIdeographicSpace() throws {
    let name = "origin/main\u{3000}"
    XCTAssertTrue(git(["update-ref", "refs/remotes/\(name)", "HEAD"]).isSuccess)
    XCTAssertTrue(
      git(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/\(name)"]).isSuccess)

    XCTAssertEqual(try collect { repo.defaultBranch(completion: $0) }, name)
  }

  func testLocalBranchUpstreamShortPreservesHEADSuffixAndSlashedRemoteUnderTagAmbiguity() throws {
    XCTAssertTrue(
      git(["remote", "add", "origin", dir.appendingPathComponent("origin.git").path]).isSuccess)
    XCTAssertTrue(
      git(["remote", "add", "team/upstream", dir.appendingPathComponent("team.git").path])
        .isSuccess)
    XCTAssertTrue(git(["update-ref", "refs/remotes/origin/feat/HEAD", "HEAD"]).isSuccess)
    XCTAssertTrue(git(["branch", "feat/HEAD"]).isSuccess)
    XCTAssertTrue(
      git(["branch", "-q", "--set-upstream-to=origin/feat/HEAD", "feat/HEAD"]).isSuccess)
    XCTAssertTrue(git(["update-ref", "refs/remotes/team/upstream/main", "HEAD"]).isSuccess)
    XCTAssertTrue(git(["branch", "team-main"]).isSuccess)
    XCTAssertTrue(
      git(["branch", "-q", "--set-upstream-to=team/upstream/main", "team-main"]).isSuccess)
    XCTAssertTrue(git(["tag", "team/upstream/main", "HEAD"]).isSuccess)
    XCTAssertTrue(git(["branch", "stacked"]).isSuccess)
    XCTAssertTrue(git(["branch", "-q", "--set-upstream-to=main", "stacked"]).isSuccess)

    let byName = Dictionary(uniqueKeysWithValues: try listLocalBranches().map { ($0.name, $0) })
    XCTAssertEqual(byName["feat/HEAD"]?.upstream?.short, "origin/feat/HEAD")
    XCTAssertEqual(byName["feat/HEAD"]?.upstream?.ref, "refs/remotes/origin/feat/HEAD")
    XCTAssertEqual(byName["team-main"]?.upstream?.short, "team/upstream/main")
    XCTAssertEqual(byName["team-main"]?.upstream?.ref, "refs/remotes/team/upstream/main")
    XCTAssertEqual(byName["stacked"]?.upstream?.short, "main")
    XCTAssertEqual(byName["stacked"]?.upstream?.ref, "refs/heads/main")
  }

  private func listWorktrees() throws -> [GitWorktree] {
    try collect { repo.worktrees(completion: $0) }
  }

  private func listLocalBranches() throws -> [GitBranch] {
    try collect { repo.localBranches(completion: $0) }
  }

  private func listRemoteBranches() throws -> [GitRemoteBranch] {
    try collect { repo.remoteBranches(completion: $0) }
  }

  private func collect<T>(_ call: (@escaping (T) -> Void) -> Void) throws -> T {
    var value: T?
    let done = expectation(description: "git 一覧")
    call {
      value = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return try XCTUnwrap(value)
  }

  private func open() throws -> GitRepo {
    let opened: GitRepo? = try collect { GitRepo.open(cwd: root, completion: $0) }
    return try XCTUnwrap(opened)
  }

  private func addWorktree(_ name: String, branch: String) throws -> String {
    let path = dir.appendingPathComponent(name).path
    XCTAssertTrue(git(["worktree", "add", "-q", "-b", branch, path, "main"]).isSuccess)
    return path
  }

  private func commit(_ name: String, in cwd: String) throws {
    try name.write(
      toFile: (cwd as NSString).appendingPathComponent("\(name).txt"), atomically: true,
      encoding: .utf8)
    XCTAssertTrue(gitIn(cwd, ["add", "-A"]).isSuccess)
    XCTAssertTrue(gitIn(cwd, ["commit", "-qm", name]).isSuccess)
  }

  private func writeCommit(tree: String, author: Data, date: Int) throws -> String {
    let file = dir.appendingPathComponent("commit-\(UUID().uuidString)")
    var object = Data("tree \(tree)\nauthor ".utf8)
    object += author
    object += Data(
      " <a@example.com> \(date) +0000\ncommitter c <c@example.com> \(date) +0000\n\nm\n".utf8)
    try object.write(to: file)
    let written = git(["hash-object", "-t", "commit", "-w", file.path])
    XCTAssertTrue(written.isSuccess)
    return written.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  @discardableResult
  private func git(_ args: [String]) -> GitRunner.Output {
    gitIn(root, args)
  }

  @discardableResult
  private func gitIn(_ cwd: String, _ args: [String]) -> GitRunner.Output {
    GitRunner.shared.runSync(args, cwd: cwd)
  }
}
