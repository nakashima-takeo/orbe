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
    XCTAssertEqual(
      try gitResult { git.unreferencedCommitCount(at: path + "-gone", completion: $0) }, nil)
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
