import OrbeTestSupport
import XCTest

@testable import Orbe

extension GitRepo.Opening {
  var isOutside: Bool {
    if case .outside = self { true } else { false }
  }
}

@MainActor
final class GitRepoOpeningTests: OrbeTestCase {
  private var repo: TempGitRepo!

  override func setUpWithError() throws {
    try super.setUpWithError()
    repo = try TempGitRepo()
  }

  private func open(_ path: String, runner: GitRunner = .shared) throws -> GitRepo.Opening {
    try gitResult { GitRepo.open(cwd: path, runner: runner, completion: $0) }
  }

  private func folder(_ name: String, gitEntry: String? = nil) throws -> String {
    let url = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    if let gitEntry { try Data(gitEntry.utf8).write(to: url.appendingPathComponent(".git")) }
    return url.path
  }

  private func assertOutside(
    _ path: String, _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let opening = try open(path)
    XCTAssertTrue(opening.isOutside, "\(message): \(opening)", file: file, line: line)
  }

  private func failure(
    opening path: String, runner: GitRunner = .shared, file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> GitFailure? {
    let opening = try open(path, runner: runner)
    guard case .failed(let failure) = opening else {
      XCTFail("失敗にならない: \(opening)", file: file, line: line)
      return nil
    }
    return failure
  }

  private func assertFailure(
    opening path: String, names gitDir: String, _ message: String, file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    guard case .reason(let reason) = try failure(opening: path, file: file, line: line) else {
      return XCTFail("\(message): 理由が無い", file: file, line: line)
    }
    XCTAssertTrue(
      reason.contains("\(gitDir), but git did not recognize it"), "\(message): \(reason)",
      file: file, line: line)
  }

  func testAFolderGitRulesOutIsOutsideInAnyLanguage() throws {
    TestEnvironment.set(["LANG": "ja_JP.UTF-8", "LC_ALL": "ja_JP.UTF-8", "LANGUAGE": "ja"])
    try assertOutside(folder("plain"), "`.git` の無いフォルダ")
    try assertOutside(
      folder("dangling", gitEntry: "gitdir: /nonexistent/orbe/.git\n"), "指すフォルダの無い `.git` ファイル")
    try assertOutside(repo.root + "/.git", "`.git` の中")
    try assertOutside(repo.addOrigin(), "作業ツリーの無いリポジトリ")
  }

  func testARepositoryGitRefusesToOpenIsAFailureWithItsReason() throws {
    guard case .reason(let invalid) = try failure(opening: folder("invalid", gitEntry: "x")) else {
      return XCTFail("理由が無い")
    }
    XCTAssertTrue(invalid.hasPrefix("fatal: invalid gitfile format: "), invalid)
    XCTAssertFalse(invalid.contains("but git did not recognize it"), "場所の入った git の文には足さない")

    TestEnvironment.set(["GIT_TEST_ASSUME_DIFFERENT_OWNER": "1"])
    guard case .reason(let dubious) = try failure(opening: repo.root) else {
      return XCTFail("理由が無い")
    }
    XCTAssertTrue(dubious.hasPrefix("fatal: detected dubious ownership in repository"), dubious)
    XCTAssertTrue(dubious.contains("\ngit config --global --add safe.directory "), dubious)
  }

  func testABrokenGitFolderIsAFailureInTheRepositoryAndItsWorktree() throws {
    let empty = try folder("empty")
    try FileManager.default.createDirectory(
      atPath: empty + "/.git", withIntermediateDirectories: false)
    for path in [empty, try folder("empty/notes")] {
      try assertFailure(
        opening: path, names: GitWorktreeRoot.normalizedPath(empty) + "/.git", "空の `.git`: \(path)")
    }

    let worktree = TestScratch.caseDir.path + "/worktree"
    XCTAssertTrue(repo.git(["worktree", "add", "-q", "-b", "side", worktree]).isSuccess)
    let gitDir = GitWorktreeRoot.normalizedPath(repo.root) + "/.git"
    let gitDirs = [(repo.root, gitDir), (worktree, gitDir + "/worktrees/worktree")]
    defer { chmod(gitDir, 0o700) }
    XCTAssertEqual(chmod(gitDir, 0), 0)
    for (path, gitDir) in gitDirs {
      try assertFailure(opening: path, names: gitDir, "読む権限の無い `.git`: \(path)")
    }
    XCTAssertEqual(chmod(gitDir, 0o700), 0)

    for (path, gitDir) in gitDirs {
      try Data().write(to: URL(fileURLWithPath: gitDir + "/HEAD"))
      try assertFailure(opening: path, names: gitDir, "HEAD が空の `.git`: \(path)")
    }
  }

  func testWithoutAnAnswerFromGitOnlyAMissingGitEntryMeansOutside() throws {
    try assertOutside(TestScratch.caseDir.path + "/gone", "親に `.git` の無い、消えたフォルダ")
    XCTAssertNotNil(try failure(opening: repo.root + "/gone"))

    let fifo = TestScratch.caseDir.appendingPathComponent("config.fifo").path
    XCTAssertEqual(mkfifo(fifo, 0o600), 0)
    XCTAssertTrue(repo.git(["config", "include.path", fifo]).isSuccess)
    let clock = ManualClock()
    var opening: GitRepo.Opening?
    GitRepo.open(cwd: repo.root, runner: GitRunner(clock: clock.waits)) { opening = $0 }
    try GitHangFixture().expireIdleLimit(on: clock, until: { opening != nil })
    guard case .failed(.timedOut) = opening else {
      return XCTFail("時間切れにならない: \(String(describing: opening))")
    }

    TestEnvironment.set(["DEVELOPER_DIR": "/nonexistent"])
    try assertOutside(folder("plain"), "開発者ツールを使えないときの、`.git` の無いフォルダ")
    guard case .reason(let missing) = try failure(opening: repo.root) else {
      return XCTFail("理由が無い")
    }
    XCTAssertTrue(missing.hasPrefix("xcrun: error: "), missing)
  }

  func testGitThatStoppedWithoutAMessageStillHasAReason() {
    let output = GitRunner.Output(
      status: 9, stdout: Data("\n".utf8), stderr: Data(), ending: .completed, exited: true)
    XCTAssertEqual(
      GitRepo.failureReason(of: output), "git stopped without an error message (status 9)")
  }
}
