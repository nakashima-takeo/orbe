import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitMarkedWorktreeTests: OrbeTestCase {
  let mark = GitCreationMark(creator: "test 1")
  private let other = GitCreationMark(creator: "test 10")

  private func add(
    _ branch: String, at path: String, commit: String = "main", in fixture: TempGitRepo
  ) throws -> GitMarkedWorktreeFailure<Never>? {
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

  func testAnExistingBranchOrFolderIsNotTaken() throws {
    let fixture = try TempGitRepo()
    let path = fixture.root + "-wt"
    XCTAssertTrue(fixture.git(["branch", "taken"]).isSuccess)
    XCTAssertEqual(
      try add("taken", at: path, in: fixture),
      .failed(.reason("a branch named 'taken' already exists")))
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    XCTAssertFalse(try hasMark(mark, "taken", in: fixture))

    try fixture.write("mine.txt", "mine\n", in: path)
    XCTAssertEqual(
      try add("topic", at: path, in: fixture), .failed(.reason("\(path): File exists")))
    XCTAssertEqual(try discard(path, in: fixture), .foreign)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: path), ["mine.txt"])
  }

  func testOtherFailuresToMakeABranchAreNotBlamedOnAnExistingBranch() throws {
    let fixture = try TempGitRepo()
    let path = fixture.root + "-wt"
    XCTAssertTrue(fixture.git(["branch", "parent"]).isSuccess)
    try fixture.write(".git/refs/heads/locked.lock", "")
    for (branch, cause) in [
      ("locked", "locked.lock': File exists"), ("bad..name", "bad name"),
      ("parent/child", "'refs/heads/parent' exists"),
    ] {
      guard case .failed(.reason(let reason)) = try add(branch, at: path, in: fixture) else {
        return XCTFail("\(branch): 作れた")
      }
      XCTAssertTrue(reason.contains(cause), reason)
      XCTAssertFalse(reason.contains("a branch named"), reason)
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
  }

  func testTheNewContainerInsideTheRepositoryIsExcludedOnce() throws {
    let fixture = try TempGitRepo()
    for name in ["a", "b"] {
      XCTAssertNil(try add(name, at: "\(fixture.root)/.worktrees/\(name)", in: fixture))
    }
    let exclude = try String(contentsOfFile: fixture.root + "/.git/info/exclude", encoding: .utf8)
    XCTAssertEqual(
      exclude.split(separator: "\n").filter { $0.hasPrefix("/") }, ["/.worktrees/"])
  }

  @MainActor
  func testOnlyAFailureAfterTheWorktreeIsMadeIsBlamedOnTheHook() throws {
    let fixture = try GitHangFixture()
    let repo = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: fixture.root, completion: $0) }.repo)
    func create(_ branch: String, base: String = "main", path: String? = nil) throws -> GitFailure?
    {
      try gitResult {
        repo.addWorktree(
          path: path ?? fixture.worktreePath, base: base,
          newBranch: GitNewBranch(name: branch, tracksBase: false), mainWorktree: fixture.root,
          completion: $0)
      }
    }
    try fixture.installHook("post-checkout", body: "echo out\necho why >&2\nexit 4")
    let failure = try XCTUnwrap(try create("a"))
    XCTAssertEqual(failure, .hook("post-checkout", status: 4, output: "why"))
    XCTAssertEqual(
      failure.text(LocalizationStore(language: .ja)),
      "post-checkout フックが終了コード 4 で失敗しました: why")
    XCTAssertEqual(
      try create("b"), .worktreePathOccupied(path: fixture.worktreePath, branch: "a"))
    guard
      case .reason(let reason) = try create("c", base: "missing", path: fixture.worktreePath + "-c")
    else {
      return XCTFail("作成元が存在しない場合は git の失敗理由が必要です")
    }
    XCTAssertTrue(reason.hasPrefix("fatal: "), reason)

    let otherRepo = try TempGitRepo()
    let linked = otherRepo.addWorktree("linked", branch: "topic")
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: linked), .intact)
    guard case .reason(let occupied) = try create("d", path: linked) else {
      return XCTFail("別リポジトリの worktree に対する Git の失敗理由が必要です")
    }
    XCTAssertTrue(occupied.hasPrefix("fatal: "), occupied)
    XCTAssertTrue(occupied.contains("already exists"), occupied)
    XCTAssertTrue(occupied.contains(linked), occupied)
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: linked), .intact)
  }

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

  func testPreAddFailuresDoNotRemoveExistingWorktreeOrLostRegistration() throws {
    let fixture = try TempGitRepo()
    let lostPath = fixture.addWorktree("lost", branch: "taken")
    try FileManager.default.removeItem(atPath: lostPath)

    XCTAssertEqual(
      try add("taken", at: lostPath, in: fixture),
      .failed(.worktreePathOccupied(path: lostPath, branch: "taken")))
    XCTAssertTrue(
      fixture.git(["worktree", "list", "--porcelain"]).stdoutText.contains(lostPath),
      "作成先の照合の失敗で既存の欠損 worktree 管理フォルダを誤削除しない")

    let repo = try fixture.open()
    XCTAssertTrue(fixture.git(["branch", "topic"]).isSuccess)
    XCTAssertEqual(
      try gitResult {
        repo.addWorktree(
          GitMarkedWorktree(
            path: lostPath, branch: "topic", source: .existing, mainWorktree: fixture.root,
            mark: mark), completion: $0)
      }, .failed(.worktreePathOccupied(path: lostPath, branch: "taken")))
    XCTAssertTrue(
      fixture.git(["worktree", "list", "--porcelain"]).stdoutText.contains(lostPath),
      "既にあるブランチを使う作成でも、欠損 worktree の登録を残す")

    let existingPath = fixture.root + "-same-mark"
    XCTAssertNil(try add("first", at: existingPath, in: fixture))
    XCTAssertEqual(
      try add("second", at: existingPath, in: fixture),
      .failed(.worktreePathOccupied(path: existingPath, branch: "first")))
    XCTAssertEqual(
      GitWorktreeCondition(ofWorktreeAt: existingPath), .intact,
      "作成先の照合の失敗で同一マークの既存 worktree を誤削除しない")
  }

  @MainActor
  func testCancelledHandleSkipsAppendingWorktreeExclude() throws {
    let fixture = try TempGitRepo()
    let repo = try fixture.open()
    let entry = try XCTUnwrap(
      GitWorktreeExclude.entry(
        worktreePath: "\(fixture.root)/.worktrees/a", worktreeRoot: fixture.root, parentIsNew: true
      ))
    let handle = GitRunner.Handle()
    handle.cancel()
    let done = expectation(description: "applyWorktreeExclude")
    repo.applyWorktreeExclude(entry, worktreeRoot: fixture.root, handle: handle) {
      done.fulfill()
    }
    wait(for: [done], timeout: 10)
    let excludePath = fixture.root + "/.git/info/exclude"
    let excludeAfterPreCancel = (try? String(contentsOfFile: excludePath, encoding: .utf8)) ?? ""
    XCTAssertFalse(excludeAfterPreCancel.contains("/.worktrees/"))

    let fifo = fixture.dir.appendingPathComponent("include.fifo").path
    XCTAssertEqual(mkfifo(fifo, 0o600), 0)
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["config", "--file", fixture.root + "/.git/config", "include.path", fifo], cwd: "/"
      ).isSuccess)
    let inFlight = GitRunner.Handle()
    var inFlightDone = false
    repo.applyWorktreeExclude(entry, worktreeRoot: fixture.root, handle: inFlight) {
      inFlightDone = true
    }
    var writer: Int32 = -1
    defer { if writer >= 0 { close(writer) } }
    pumpMain(
      until: {
        writer = open(fifo, O_WRONLY | O_NONBLOCK)
        return writer >= 0
      },
      timeout: 10, "前提: git check-ignore が FIFO を開いて実行中で待機している")
    let empty = fifo + "-empty"
    FileManager.default.createFile(atPath: empty, contents: nil)
    XCTAssertEqual(rename(empty, fifo), 0)
    inFlight.cancel()
    pumpMain(until: { inFlightDone }, timeout: 10)
    let excludeAfterInFlightCancel =
      (try? String(contentsOfFile: excludePath, encoding: .utf8)) ?? ""
    XCTAssertFalse(
      excludeAfterInFlightCancel.contains("/.worktrees/"),
      "check-ignore 実行中キャンセルでは .git/info/exclude へ追記しない")
  }
}

extension GitRepo {
  func addWorktree(
    _ new: GitMarkedWorktree, handle: GitRunner.Handle = .init(),
    completion: @escaping (GitMarkedWorktreeFailure<Never>?) -> Void
  ) {
    addWorktree(
      new, handle: handle,
      validate: { () -> Never? in nil },
      onAbort: { abort, finish in finish(abort.failure) },
      completion: { result in
        switch result {
        case .added: completion(nil)
        case .cancelledBeforeEnter: completion(.cancelled)
        case .aborted(let failure): completion(failure)
        }
      })
  }
}
