import OrbeTestSupport
import XCTest

@testable import Orbe

/// worktree を消すと失われるものの調べ方。
final class GitRepoWorktreeFindingsTests: OrbeTestCase {
  // MARK: - 実物の状態

  func testTheConditionTellsBrokenWorktreesFromIntactOnes() throws {
    let repo = try TempGitRepo()
    let path = repo.addWorktree("wt", branch: "topic")
    let manager = FileManager.default
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: path), .intact)

    let gitDir = try XCTUnwrap(GitWorktreeOperationProbe.gitDir(worktreeAt: path))
    try "initializing\n".write(toFile: gitDir + "/locked", atomically: true, encoding: .utf8)
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: path), .broken, "作っている途中")
    try "portable disk\n".write(toFile: gitDir + "/locked", atomically: true, encoding: .utf8)
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: path), .intact, "人のロック")

    let copy = path + "-copy"
    try manager.copyItem(atPath: path, toPath: copy)
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: copy), .broken, "管理フォルダは元を指す")

    try manager.removeItem(atPath: gitDir)
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: path), .broken, "管理フォルダが無い")
    try manager.removeItem(atPath: path + "/.git")
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: path), .broken, "外側のリポジトリの中のフォルダ")
    try manager.removeItem(atPath: path)
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: path), .missing)
  }

  // MARK: - リポジトリを開く

  private func open(mainWorktree path: String) throws -> GitRepo? {
    try gitResult { GitRepo.open(mainWorktree: path, completion: $0) }
  }

  func testOnlyTheRepositoryItselfOpensFromItsMainWorktree() throws {
    let outer = try TempGitRepo()
    let bare = outer.addOrigin()
    XCTAssertEqual(try open(mainWorktree: outer.root)?.root, outer.root)
    XCTAssertNotNil(try open(mainWorktree: bare), "作業ツリーの無いリポジトリ")
    XCTAssertNil(try open(mainWorktree: outer.root + "-gone"))

    try outer.write("inner/file", "")
    XCTAssertNil(try open(mainWorktree: outer.root + "/inner"), "外側のリポジトリを開かない")
  }

  // MARK: - コミットの数

  private func commit(_ repo: TempGitRepo, at path: String) {
    XCTAssertTrue(repo.git(["commit", "-q", "--allow-empty", "-m", "x"], in: path).isSuccess)
  }

  func testCommitsOfABranchAreCountedFromItsStart() throws {
    let repo = try TempGitRepo()
    let start = repo.head()
    let path = repo.addWorktree("wt", branch: "topic")
    let git = try repo.open()
    let count = {
      try gitResult { git.commitCount(ofBranch: "topic", since: start, completion: $0) }
    }
    XCTAssertEqual(try count(), 0)
    commit(repo, at: path)
    commit(repo, at: path)
    XCTAssertEqual(try count(), 2)
    XCTAssertEqual(
      try gitResult { git.commitCount(ofBranch: "gone", since: start, completion: $0) }, nil)
  }

  /// どのブランチ・タグ・リモートからも辿れないコミットだけを数える。
  func testOnlyCommitsNothingElseHoldsAreUnreferenced() throws {
    let repo = try TempGitRepo()
    let path = repo.addWorktree("wt", branch: "topic")
    let git = try repo.open()
    let count = { try gitResult { git.unreferencedCommitCount(at: path, completion: $0) } }
    commit(repo, at: path)
    XCTAssertEqual(try count(), 0, "ブランチが持っている")
    XCTAssertTrue(repo.git(["checkout", "-q", "--detach"], in: path).isSuccess)
    commit(repo, at: path)
    XCTAssertEqual(try count(), 1)
    XCTAssertTrue(repo.git(["tag", "kept"], in: path).isSuccess)
    XCTAssertEqual(try count(), 0, "タグが持っている")
    try repo.write("HEAD", "x\n", in: path)
    XCTAssertEqual(try count(), 0, "HEAD という名前のファイルがあっても数える")
    XCTAssertTrue(repo.git(["checkout", "-q", "--orphan", "empty"], in: path).isSuccess)
    XCTAssertEqual(try count(), 0, "コミットの無いブランチ")
    try FileManager.default.removeItem(atPath: path + "/.git")
    try repo.write(".git", "gitdir: \(repo.root)/gone\n", in: path)
    XCTAssertEqual(try count(), nil, "管理フォルダとのつながりが切れている")
  }

  func testCommitsOfAWorktreeWhoseFolderIsGoneAreCountedUntilItIsPruned() throws {
    let repo = try TempGitRepo()
    let paths = ["a": "one", "b": "two", "line\nbreak": "three"].sorted { $0.key < $1.key }
      .map { repo.addWorktree($0.key, branch: $0.value) }
    let git = try repo.open()
    let count = { path in
      try gitResult { git.unreferencedCommitCount(at: path, completion: $0) }
    }
    for (index, path) in paths.enumerated() {
      XCTAssertTrue(repo.git(["checkout", "-q", "--detach"], in: path).isSuccess)
      for _ in 0...index { commit(repo, at: path) }
      try FileManager.default.removeItem(atPath: path)
    }
    XCTAssertEqual(try paths.map(count), [1, 2, 3])
    let worktrees = repo.root + "/.git/worktrees"
    try repo.write("a/gitdir", "../../../a/.git\n", in: worktrees)
    XCTAssertEqual(try count(paths[0]), 1, "相対パスの登録")
    try FileManager.default.removeItem(atPath: worktrees + "/b/gitdir")
    XCTAssertEqual(try count(paths[0]), 1, "登録の壊れた、ほかの管理フォルダ")
    try repo.write("b/gitdir/unreadable", "", in: worktrees)
    XCTAssertNil(try count(paths[0]), "どの worktree のものか分からない管理フォルダがある")
    XCTAssertTrue(repo.git(["worktree", "prune", "--expire", "now"]).isSuccess)
    XCTAssertEqual(try paths.map(count), [0, 0, 0])
    try repo.write("worktrees", "", in: repo.root + "/.git")
    XCTAssertNil(try count(paths[0]), "管理フォルダの一覧を読めない")
  }

  func testUnpushedCommitsOfSubmodulesAreCountedEvenAfterDeinit() throws {
    let repo = try TempGitRepo()
    try repo.addSubmodule("lib")
    let path = repo.addWorktree("wt", branch: "topic")
    let git = try repo.open()
    let count = { try gitResult { git.unpushedSubmoduleCommitCount(at: path, completion: $0) } }
    XCTAssertEqual(try count(), 0, "サブモジュールを初期化していない")
    XCTAssertTrue(
      repo.git(
        ["-c", "protocol.file.allow=always", "submodule", "update", "--init", "-q"], in: path
      ).isSuccess)
    XCTAssertEqual(try count(), 0)

    let lib = path + "/lib"
    for args in [["config", "user.email", "t@example.com"], ["config", "user.name", "t"]] {
      XCTAssertTrue(repo.git(args, in: lib).isSuccess)
    }
    commit(repo, at: lib)
    XCTAssertEqual(try count(), 1)
    try repo.write("t.txt", "changed\n", in: lib)
    XCTAssertTrue(repo.git(["stash", "-q"], in: lib).isSuccess)
    let stashed = try XCTUnwrap(try count())
    XCTAssertGreaterThan(stashed, 1, "スタッシュも数える")
    XCTAssertTrue(repo.git(["submodule", "deinit", "-q", "-f", "lib"], in: path).isSuccess)
    XCTAssertEqual(try count(), stashed, "作業ツリーから外しても、コミットは残っている")
  }

  func testCommitsOfASubmoduleTakenOutOfTheWorktreeAreCounted() throws {
    let repo = try TempGitRepo()
    try repo.addSubmodule("lib")
    let path = repo.addWorktree("wt", branch: "topic")
    let git = try repo.open()
    let count = { try gitResult { git.unpushedSubmoduleCommitCount(at: path, completion: $0) } }
    for (args, cwd) in [
      (["-c", "protocol.file.allow=always", "submodule", "update", "--init", "-q"], path),
      (["config", "user.email", "t@example.com"], path + "/lib"),
      (["config", "user.name", "t"], path + "/lib"),
    ] {
      XCTAssertTrue(repo.git(args, in: cwd).isSuccess, "\(args)")
    }
    commit(repo, at: path + "/lib")
    XCTAssertEqual(try count(), 1)
    XCTAssertTrue(repo.git(["rm", "-q", "-f", "lib"], in: path).isSuccess)
    XCTAssertFalse(FileManager.default.fileExists(atPath: path + "/lib"))
    XCTAssertEqual(try count(), 1)
  }

  func testCommitsOfRepositoriesMadeInsideAWorktreeAreCounted() throws {
    let repo = try TempGitRepo()
    try repo.addSubmodule("lib")
    let source = repo.dir.path + "-lib"
    let git = try repo.open()
    let identity = ["-c", "user.email=t@example.com", "-c", "user.name=t"]
    func count(_ name: String, _ make: (String) throws -> Void) throws -> Int? {
      let path = repo.addWorktree("wt-\(name)", branch: name)
      try make(path)
      for args in [["add", "-A"], ["commit", "-qm", "nested"]] {
        XCTAssertTrue(repo.git(args, in: path).isSuccess, "\(args)")
      }
      XCTAssertEqual(repo.git(["status", "--porcelain"], in: path).stdoutText, "")
      return try gitResult { git.unpushedSubmoduleCommitCount(at: path, completion: $0) }
    }
    func clone(into path: String) {
      XCTAssertTrue(repo.git(["clone", "-q", source, path + "/made here"]).isSuccess)
    }
    XCTAssertEqual(
      try count("init") { try makeRepository(at: $0 + "/made here", in: repo) }, 1)
    XCTAssertEqual(try count("clone", clone), 0)
    XCTAssertEqual(
      try count("commit") { path in
        clone(into: path)
        XCTAssertTrue(
          repo.git(
            identity + ["commit", "-q", "--allow-empty", "-m", "x"], in: path + "/made here"
          )
          .isSuccess)
      }, 1)
    XCTAssertEqual(
      try count("inner") { path in
        let lib = path + "/lib"
        let allow = ["-c", "protocol.file.allow=always"]
        XCTAssertTrue(
          repo.git(allow + ["submodule", "update", "--init", "-q"], in: path).isSuccess)
        try makeRepository(at: lib + "/made", in: repo)
        for args in [
          ["add", "made"], identity + ["commit", "-qm", "made"],
          ["push", "-q", "origin", "HEAD:refs/heads/pushed"],
        ] {
          XCTAssertTrue(repo.git(args, in: lib).isSuccess, "\(args)")
        }
      }, 1)
  }

  func testARepositoryThatCannotBeReadInsideAWorktreeLeavesTheCountUnknown() throws {
    let repo = try TempGitRepo()
    let path = repo.addWorktree("wt", branch: "topic")
    try makeRepository(at: path + "/made", in: repo)
    XCTAssertTrue(repo.git(["add", "made"], in: path).isSuccess)
    let git = try repo.open()
    let count = { try gitResult { git.unpushedSubmoduleCommitCount(at: path, completion: $0) } }
    XCTAssertEqual(try count(), 1)
    try FileManager.default.removeItem(atPath: path + "/made/.git/HEAD")
    XCTAssertNil(try count())
    try FileManager.default.removeItem(atPath: path + "/made/.git")
    XCTAssertEqual(try count(), 0)
  }

  func testUntrackedFilesInSubmodulesAreCountedWhateverTheSettings() throws {
    let repo = try TempGitRepo()
    try repo.addSubmodule("lib")
    let git = try repo.open()
    XCTAssertTrue(
      repo.git(["config", "status.showUntrackedFiles", "no"], in: repo.root + "/lib").isSuccess)
    try repo.write("lib/new.txt", "x\n")
    XCTAssertEqual(
      try gitResult { git.worktreeStatusCounts(at: repo.root, completion: $0) },
      GitWorktreeStatusCounts(modified: 1, untracked: 0))
  }

  func testChangesInNestedSubmodulesAreCountedWhateverTheSettings() throws {
    let repo = try TempGitRepo()
    try repo.addSubmodule("lib")
    let git = try repo.open()
    let lib = repo.root + "/lib"
    try makeRepository(at: lib + "/made", in: repo)
    for (args, cwd) in [
      (["add", "made"], lib), (["commit", "-qm", "nested"], lib),
      (["config", "diff.ignoreSubmodules", "dirty"], lib), (["commit", "-qam", "lib"], repo.root),
    ] {
      XCTAssertTrue(repo.git(args, in: cwd).isSuccess, "\(args)")
    }
    let counts = { try gitResult { git.worktreeStatusCounts(at: repo.root, completion: $0) } }
    XCTAssertEqual(try counts(), GitWorktreeStatusCounts(modified: 0, untracked: 0))
    try repo.write("made/t.txt", "changed\n", in: lib)
    XCTAssertEqual(try counts(), GitWorktreeStatusCounts(modified: 1, untracked: 0))
  }

  private func makeRepository(at path: String, in repo: TempGitRepo) throws {
    try repo.write("t.txt", "t\n", in: path)
    for args in [
      ["init", "-q", "-b", "main"], ["add", "-A"],
      ["-c", "user.email=t@example.com", "-c", "user.name=t", "commit", "-qm", "x"],
    ] {
      XCTAssertTrue(repo.git(args, in: path).isSuccess, "\(args)")
    }
  }
}

/// 完了の閉包で返る git の結果を待って受ける。
func gitResult<T>(
  file: StaticString = #filePath, line: UInt = #line, _ call: (@escaping (T) -> Void) -> Void
) throws -> T {
  var result: T?
  call { result = $0 }
  pumpMain(until: { result != nil }, timeout: 20, "git の結果が届く", file: file, line: line)
  return try XCTUnwrap(result, file: file, line: line)
}
