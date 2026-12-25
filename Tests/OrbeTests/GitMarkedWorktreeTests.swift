import OrbeTestSupport
import XCTest

@testable import Orbe

/// 印を付けて作るブランチと worktree。既にあるものを奪わず、印の無いものを消さない。
final class GitMarkedWorktreeTests: OrbeTestCase {
  private let mark = GitCreationMark(creator: "test 1")
  private let other = GitCreationMark(creator: "test 10")

  private func add(
    _ branch: String, at path: String, commit: String = "main", in fixture: TempGitRepo
  ) throws -> GitFailure? {
    let repo = try fixture.open()
    return try gitResult {
      repo.addWorktree(
        GitMarkedWorktree(
          path: path, branch: branch, commit: commit, mainWorktree: fixture.root, mark: mark),
        handle: .init(), completion: $0)
    }
  }

  private func hasMark(
    _ mark: GitCreationMark, _ branch: String, in fixture: TempGitRepo
  ) throws -> Bool {
    let repo = try fixture.open()
    return try gitResult { repo.hasMark(mark, onBranch: branch, completion: $0) }
  }

  private func discard(
    _ path: String, gitHasWritten: Bool = false, in fixture: TempGitRepo
  ) throws -> GitWorktreeDiscard {
    let repo = try fixture.open()
    return try gitResult {
      repo.discardWorktree(
        path: path, mark: mark, gitHasWritten: gitHasWritten, completion: $0)
    }
  }

  // MARK: - 印

  func testAFolderIsMarkedOnlyWhenItIsMade() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("parent/folder").path
    let manager = FileManager.default
    XCTAssertNil(mark.createFolder(at: folder))
    XCTAssertTrue(mark.isOn(folder: folder))
    XCTAssertFalse(other.isOn(folder: folder))
    XCTAssertFalse(GitCreationMark(creator: "test").isOn(folder: folder))
    XCTAssertEqual(other.createFolder(at: folder), .reason("\(folder): File exists"))
    XCTAssertTrue(mark.isOn(folder: folder), "既にあるフォルダの印は変えない")

    let link = folder + "-link"
    try manager.createSymbolicLink(atPath: link, withDestinationPath: folder)
    XCTAssertFalse(mark.isOn(folder: link), "リンクの先は見ない")
    try manager.removeItem(atPath: folder)
    XCTAssertEqual(mark.createFolder(at: link), .reason("\(link): File exists"), "リンク切れ")
    try manager.createDirectory(atPath: folder, withIntermediateDirectories: false)
    XCTAssertFalse(mark.isOn(folder: folder), "作り直したフォルダ")
  }

  func testABranchKeepsItsMarkUntilItIsMadeAgain() throws {
    let fixture = try TempGitRepo()
    let path = fixture.root + "-wt"
    XCTAssertNil(try add("topic", at: path, in: fixture))
    XCTAssertTrue(
      fixture.git(["commit", "-q", "--allow-empty", "-m", "x"], in: path).isSuccess)
    XCTAssertTrue(try hasMark(mark, "topic", in: fixture))
    XCTAssertFalse(try hasMark(other, "topic", in: fixture))
    XCTAssertFalse(try hasMark(mark, "main", in: fixture))
    XCTAssertFalse(try hasMark(mark, "missing", in: fixture))

    XCTAssertTrue(fixture.git(["checkout", "-q", "--detach"], in: path).isSuccess)
    XCTAssertTrue(fixture.git(["branch", "-q", "-D", "topic"]).isSuccess)
    XCTAssertTrue(fixture.git(["branch", "topic"]).isSuccess)
    XCTAssertFalse(try hasMark(mark, "topic", in: fixture), "作り直したブランチ")
  }

  // MARK: - 作る

  func testAnExistingBranchOrFolderIsNotTaken() throws {
    let fixture = try TempGitRepo()
    let path = fixture.root + "-wt"
    XCTAssertTrue(fixture.git(["branch", "taken"]).isSuccess)
    XCTAssertEqual(
      try add("taken", at: path, in: fixture),
      .reason("a branch named 'taken' already exists"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    XCTAssertFalse(try hasMark(mark, "taken", in: fixture))

    try fixture.write("mine.txt", "mine\n", in: path)
    XCTAssertEqual(try add("topic", at: path, in: fixture), .reason("\(path): File exists"))
    XCTAssertEqual(try discard(path, in: fixture), .foreign)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: path), ["mine.txt"])
  }

  /// 同じ名前のブランチが無いのに作れないときは、git の理由をそのまま渡す。
  func testOtherFailuresToMakeABranchAreNotBlamedOnAnExistingBranch() throws {
    let fixture = try TempGitRepo()
    let path = fixture.root + "-wt"
    XCTAssertTrue(fixture.git(["branch", "parent"]).isSuccess)
    try fixture.write(".git/refs/heads/locked.lock", "")
    for (branch, cause) in [
      ("locked", "locked.lock': File exists"), ("bad..name", "bad name"),
      ("parent/child", "'refs/heads/parent' exists"),
    ] {
      guard case .reason(let reason) = try add(branch, at: path, in: fixture) else {
        return XCTFail("\(branch): 作れた")
      }
      XCTAssertTrue(reason.contains(cause), reason)
      XCTAssertFalse(reason.contains("a branch named"), reason)
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
  }

  /// main worktree の中に、置き場のフォルダごと作ったら、置き場を 1 行で除外する。
  func testTheNewContainerInsideTheRepositoryIsExcludedOnce() throws {
    let fixture = try TempGitRepo()
    for name in ["a", "b"] {
      XCTAssertNil(try add(name, at: "\(fixture.root)/.worktrees/\(name)", in: fixture))
    }
    let exclude = try String(contentsOfFile: fixture.root + "/.git/info/exclude", encoding: .utf8)
    XCTAssertEqual(
      exclude.split(separator: "\n").filter { $0.hasPrefix("/") }, ["/.worktrees/"])
  }

  /// worktree が出来上がった後の失敗だけを、hook の失敗とする。
  @MainActor
  func testOnlyAFailureAfterTheWorktreeIsMadeIsBlamedOnTheHook() throws {
    let fixture = try GitHangFixture()
    let repo = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: fixture.root, completion: $0) })
    func create(_ branch: String, base: String = "main") throws -> GitFailure? {
      try gitResult {
        repo.addWorktree(
          path: fixture.worktreePath, base: base,
          newBranch: GitNewBranch(name: branch, tracksBase: false), mainWorktree: fixture.root,
          completion: $0)
      }
    }
    try fixture.installHook("post-checkout", body: "echo out\necho why >&2\nexit 4")
    let failure = try XCTUnwrap(try create("a"))
    XCTAssertEqual(failure, .hook("post-checkout", status: 4, output: "why"))
    XCTAssertEqual(
      failure.text(LocalizationStore(language: .ja)),
      "post-checkout フックが終了コード 4 で失敗しました\nwhy")
    for (branch, base) in [("b", "main"), ("c", "missing")] {
      guard case .reason(let reason) = try create(branch, base: base) else {
        return XCTFail("git の失敗を hook の失敗とした")
      }
      XCTAssertTrue(reason.hasPrefix("fatal: "), reason)
    }
  }

  // MARK: - 消す

  func testDiscardingRemovesWhatGitWrote() throws {
    let fixture = try TempGitRepo()
    let path = fixture.root + "-wt"
    let ways: [(String) throws -> Void] = [
      { _ in },
      { try FileManager.default.removeItem(atPath: $0 + "/.git") },
      { try FileManager.default.removeItem(atPath: $0) },
      {
        let gitDir = try XCTUnwrap(GitWorktreeOperationProbe.gitDir(worktreeAt: $0))
        try "initializing".write(toFile: gitDir + "/locked", atomically: true, encoding: .utf8)
      },
    ]
    for (index, breakWorktree) in ways.enumerated() {
      XCTAssertNil(try add("topic\(index)", at: path, in: fixture))
      try breakWorktree(path)
      XCTAssertEqual(try discard(path, in: fixture), .discarded, "\(index)")
      XCTAssertFalse(FileManager.default.fileExists(atPath: path), "\(index)")
      XCTAssertFalse(
        fixture.git(["worktree", "list", "--porcelain"]).stdoutText.contains(path), "\(index)")
    }
  }

  /// フォルダを作ってから git が書き始めるまでに置かれたファイルは、消さない。
  func testDiscardingKeepsFilesInAFolderGitHasNotWrittenTo() throws {
    let fixture = try TempGitRepo()
    let path = fixture.root + "-wt"
    XCTAssertNil(mark.createFolder(at: path))
    try fixture.write("mine.txt", "mine\n", in: path)
    XCTAssertEqual(try discard(path, in: fixture), .failed)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: path), ["mine.txt"])
    XCTAssertEqual(try discard(path, gitHasWritten: true, in: fixture), .discarded)

    XCTAssertNil(mark.createFolder(at: path))
    XCTAssertEqual(try discard(path, in: fixture), .discarded)
  }
}
