import XCTest

@testable import Orbe

final class GitRepoObserveTests: OrbeTestCase {
  private var repo: TempGitRepo!

  override func setUpWithError() throws {
    repo = try TempGitRepo()
  }

  func testGitDirResolvesForMainAndLinkedWorktrees() throws {
    let main = try repo.open()
    XCTAssertEqual(
      GitWorktreeRoot.normalizedPath(main.gitDir), repo.root + "/.git")
    XCTAssertEqual(GitWorktreeRoot.normalizedPath(main.commonDir), repo.root + "/.git")

    let linkedRoot = repo.addWorktree("wt", branch: "feat/wt")
    var linked: GitRepo?
    let done = expectation(description: "open linked")
    GitRepo.open(cwd: linkedRoot) {
      linked = $0.repo
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    let opened = try XCTUnwrap(linked)
    XCTAssertEqual(GitWorktreeRoot.normalizedPath(opened.root), linkedRoot)
    XCTAssertEqual(GitWorktreeRoot.normalizedPath(opened.gitDir), repo.root + "/.git/worktrees/wt")
    XCTAssertEqual(GitWorktreeRoot.normalizedPath(opened.commonDir), repo.root + "/.git")
  }

  func testStatusReflectsTheWorktreeRegardlessOfUserSettings() throws {
    let git = try repo.open()
    XCTAssertTrue(repo.git(["config", "status.showUntrackedFiles", "no"]).isSuccess)
    try repo.write("a.txt", "changed\n")
    try repo.write("b.txt", "new\n")
    XCTAssertTrue(repo.git(["add", "b.txt"]).isSuccess)
    try repo.write("notes.txt", "n\n")
    try repo.write("dir/inner.txt", "i\n")
    try repo.write("dir/deeper/x.txt", "x\n")
    try FileManager.default.createDirectory(
      atPath: repo.root + "/nested", withIntermediateDirectories: true)
    XCTAssertTrue(repo.git(["init", "-q"], in: repo.root + "/nested").isSuccess)
    try repo.write("nested/n.txt", "n\n")

    let status = try XCTUnwrap(self.status(git))
    XCTAssertEqual(status.badge(of: "a.txt"), .modified)
    XCTAssertEqual(status.badge(of: "b.txt"), .added)
    XCTAssertEqual(status.badge(of: "notes.txt"), .untracked)
    XCTAssertEqual(status.entries["dir/inner.txt"]?.unstaged, .untracked, "フォルダの中も 1 件ずつ")
    XCTAssertEqual(status.entries["dir/deeper/x.txt"]?.unstaged, .untracked)
    XCTAssertEqual(status.untrackedDirectories, ["nested"], "入れ子のリポジトリだけがディレクトリの形")
    XCTAssertEqual(status.badge(of: "nested/n.txt"), .untracked)
  }

  func testAFileRemovedOnlyFromTheIndexIsBothAStagedDeletionAndUntracked() throws {
    let git = try repo.open()
    XCTAssertTrue(repo.git(["rm", "-q", "--cached", "a.txt"]).isSuccess)

    let status = try XCTUnwrap(self.status(git))
    XCTAssertEqual(
      status.entries["a.txt"], GitStatus.Entry(staged: .deleted, unstaged: .untracked))
    XCTAssertEqual(status.badge(of: "a.txt"), .untracked, "ツリーの印は未追跡のまま")
  }

  func testStatusIsComparedWithThePreviousValue() throws {
    let git = try repo.open()
    let first = try XCTUnwrap(status(git))
    XCTAssertEqual(read(git, comparedTo: first), .unchanged)

    try repo.write("b.txt", "new\n")
    guard case .changed(let second) = read(git, comparedTo: first) else {
      return XCTFail("未追跡が増えたら変わる")
    }
    XCTAssertEqual(second.entries["b.txt"]?.unstaged, .untracked)

    try FileManager.default.removeItem(atPath: repo.root + "/.git/HEAD")
    XCTAssertEqual(read(git, comparedTo: second), .failed)
  }

  func testStatusReadsTheBranchRegardlessOfUserSettings() throws {
    let git = try repo.open()
    XCTAssertTrue(repo.git(["config", "status.aheadBehind", "false"]).isSuccess)
    XCTAssertTrue(repo.git(["config", "status.renames", "false"]).isSuccess)
    repo.addOrigin()
    try repo.advanceOrigin(writing: "o.txt", "o\n")
    XCTAssertTrue(repo.git(["fetch", "-q"]).isSuccess)
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "local"]).isSuccess)
    XCTAssertTrue(repo.git(["mv", "a.txt", "moved.txt"]).isSuccess)

    let status = try XCTUnwrap(self.status(git))
    XCTAssertEqual(
      status.branch,
      GitStatus.Branch(
        name: "main", commit: repo.head(),
        upstream: GitStatus.Upstream(
          name: "origin/main", divergence: GitStatus.Divergence(ahead: 1, behind: 1))))
    XCTAssertEqual(status.entries["moved.txt"]?.staged, .renamed)
    XCTAssertEqual(status.entries["moved.txt"]?.originalPath, "a.txt")

    XCTAssertTrue(repo.git(["update-ref", "-d", "refs/remotes/origin/main"]).isSuccess)
    XCTAssertEqual(
      self.status(git)?.branch?.upstream, GitStatus.Upstream(name: "origin/main", divergence: nil),
      "upstream が消えたら数は不明")

    XCTAssertTrue(repo.git(["checkout", "-q", "--detach"]).isSuccess)
    XCTAssertEqual(
      self.status(git)?.branch, GitStatus.Branch(name: nil, commit: repo.head(), upstream: nil))

    let fresh = try TempGitRepo(initialCommit: false)
    XCTAssertEqual(
      self.status(try fresh.open())?.branch,
      GitStatus.Branch(name: "main", commit: nil, upstream: nil))
  }

  func testStatusDoesNotRewriteTheIndex() throws {
    let git = try repo.open()
    let index = repo.root + "/.git/index"
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: repo.root + "/a.txt")
    let before = try Data(contentsOf: URL(fileURLWithPath: index))

    XCTAssertNotNil(status(git))
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: index)), before)
  }

  func testIndexEntriesAndBlobFollowTheIndex() throws {
    let git = try repo.open()
    let before = try XCTUnwrap(indexEntries(git, ["a.txt", "missing.txt"]))
    XCTAssertEqual(before.count, 1)
    let oid = try XCTUnwrap(before["a.txt"])
    XCTAssertEqual(blob(git, oid).flatMap { String(data: $0, encoding: .utf8) }, "one\n")

    try repo.write("a.txt", "two\n")
    XCTAssertEqual(
      try XCTUnwrap(indexEntries(git, ["a.txt"]))["a.txt"], oid, "作業ツリーの編集では index は変わらない")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let after = try XCTUnwrap(indexEntries(git, ["a.txt"]))["a.txt"]
    XCTAssertNotEqual(after, oid)
    XCTAssertEqual(
      blob(git, try XCTUnwrap(after)).flatMap { String(data: $0, encoding: .utf8) }, "two\n")
    XCTAssertEqual(try XCTUnwrap(indexEntries(git, [])), [:], "空の問い合わせは空")
    XCTAssertNil(blob(git, "0000000000000000000000000000000000000000"), "無い OID は nil")
  }

  func testIndexEntriesTakeFileNamesLiterally() throws {
    let git = try repo.open()
    let names = [":colon.txt", ":(x)weird.txt", "brackets[1].txt", "star*.txt", ":^neg.txt"]
    let decoys = ["brackets1.txt", "star1.txt"]
    for name in names + decoys { try repo.write(name, "\(name)\n") }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)

    let entries = try XCTUnwrap(indexEntries(git, names))
    XCTAssertEqual(Set(entries.keys), Set(names), "5 つとも引け、glob が index にある囮に当たらない")

    TestEnvironment.set(["GIT_LITERAL_PATHSPECS": "1"])
    XCTAssertEqual(
      try XCTUnwrap(indexEntries(git, names)).count, names.count, "環境の pathspec 設定に左右されない")
    TestEnvironment.set(["GIT_ICASE_PATHSPECS": "1"])
    XCTAssertNotNil(headEntries(git, ["a.txt"])?["a.txt"], "HEAD の版も、環境の大小無視の設定に左右されない")
    let uppercased = names.map { $0.uppercased() }
    XCTAssertEqual(
      try XCTUnwrap(indexEntries(git, uppercased)), [:],
      "区別する規則では、環境が大小無視の照合を求めていても当たらない")
    let ignoringCase = GitPathSpelling(ignoresCase: true)
    XCTAssertEqual(
      Set(try XCTUnwrap(indexEntries(git, uppercased, spelling: ignoringCase)).keys),
      Set(uppercased), "区別しない規則では、5 つとも求めた綴りの鍵で引ける")
    XCTAssertEqual(
      try XCTUnwrap(indexEntries(git, names, spelling: ignoringCase)), entries,
      "一致する綴りの結果は、規則に依らない")
  }

  func testVersionEntriesTellASubmoduleFromAFile() throws {
    try repo.addSubmodule("sub")
    let git = try repo.open()
    let commit = repo.git(["-C", "sub", "rev-parse", "HEAD"]).stdoutText.trimmingCharacters(
      in: .newlines)
    let index = try XCTUnwrap(indexVersions(git, ["sub", "a.txt"]))
    XCTAssertEqual(index["sub"], .submodule(commit))
    XCTAssertNotNil(files(index)?["a.txt"], "ファイルは blob")
    XCTAssertEqual(try XCTUnwrap(headVersions(git, ["sub"]))["sub"], .submodule(commit))
    XCTAssertEqual(submoduleHead(git, "sub"), commit)
    try FileManager.default.createDirectory(
      at: URL(fileURLWithPath: repo.root).appendingPathComponent("plain"),
      withIntermediateDirectories: true)
    XCTAssertNil(submoduleHead(git, "plain"), "親のリポジトリの HEAD を答えない")
  }

  func testHeadEntriesFindANameAskedInNFD() throws {
    let git = try repo.open()
    try repo.write("\u{304C}.txt", "ga\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "ga"]).isSuccess)
    let nfd = "\u{304B}\u{3099}.txt"
    XCTAssertEqual(try XCTUnwrap(headEntries(git, [nfd])).count, 1)
  }

  func testIndexEntriesDistinguishIntentToAddFromEmptyFile() throws {
    let git = try repo.open()
    try repo.write("ita.txt", "hello\n")
    try repo.write("empty.txt", "")
    XCTAssertTrue(repo.git(["add", "-N", "ita.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["add", "empty.txt"]).isSuccess)
    let emptyOid = "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391"

    let first = try XCTUnwrap(indexVersions(git, ["ita.txt", "empty.txt", "a.txt"]))
    XCTAssertEqual(first["ita.txt"], .intentToAdd(emptyOid))
    XCTAssertEqual(first["empty.txt"], .file(emptyOid))
    XCTAssertNotNil(files(first)?["a.txt"])

    try repo.write("ita.txt", "")
    XCTAssertTrue(repo.git(["add", "ita.txt"]).isSuccess)
    let second = try XCTUnwrap(indexVersions(git, ["ita.txt"]))
    XCTAssertEqual(second["ita.txt"], .file(emptyOid))
  }

  private func status(_ git: GitRepo) -> GitStatus? {
    guard case .changed(let status) = read(git, comparedTo: nil) else { return nil }
    return status
  }

  private func read(_ git: GitRepo, comparedTo previous: GitStatus?) -> GitStatusRead? {
    var result: GitStatusRead?
    let done = expectation(description: "status")
    git.status(comparedTo: previous, spelling: .exact) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  private func headEntries(_ git: GitRepo, _ paths: [String]) -> [String: String]? {
    files(headVersions(git, paths))
  }

  private func indexEntries(
    _ git: GitRepo, _ paths: [String], spelling: GitPathSpelling = .exact
  ) -> [String: String]? {
    files(indexVersions(git, paths, spelling: spelling))
  }

  private func files(_ entries: [String: GitVersionEntry]?) -> [String: String]? {
    entries?.compactMapValues {
      if case .file(let oid) = $0 { return oid }
      return nil
    }
  }

  private func headVersions(_ git: GitRepo, _ paths: [String]) -> [String: GitVersionEntry]? {
    var result: [String: GitVersionEntry]?
    let done = expectation(description: "ls-tree")
    git.headEntries(relativePaths: paths) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  private func indexVersions(
    _ git: GitRepo, _ paths: [String], spelling: GitPathSpelling = .exact
  ) -> [String: GitVersionEntry]? {
    var result: [String: GitVersionEntry]?
    let done = expectation(description: "ls-files")
    git.indexEntries(relativePaths: paths, spelling: spelling) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  private func submoduleHead(_ git: GitRepo, _ path: String) -> String? {
    var result: String?
    let done = expectation(description: "rev-parse")
    git.submoduleHead(relativePath: path) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  private func blob(_ git: GitRepo, _ oid: String) -> Data? {
    var result: Data?
    let done = expectation(description: "cat-file")
    git.blob(oid: oid, relativePath: "a.txt") {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }
}
