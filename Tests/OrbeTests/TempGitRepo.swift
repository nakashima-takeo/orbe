import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class TempGitRepo {
  let dir: URL
  let root: String

  init(name: String = "orbe-repo", initialCommit: Bool = true) throws {
    dir = TestScratch.caseDir.appendingPathComponent(
      "\(name)-\(UUID().uuidString)", isDirectory: true)
    try Self.place(at: dir, initialCommit: initialCommit)
    root = GitWorktreeRoot.normalizedPath(dir.path)
  }

  static func place(at destination: URL, initialCommit: Bool = true) throws {
    try (initialCommit ? committed : uncommitted).copy(to: destination)
  }

  private nonisolated(unsafe) static let uncommitted = GitFixtureTemplate(
    name: "orbe-repo-uncommitted", build: initialize)

  private nonisolated(unsafe) static let committed = GitFixtureTemplate(name: "orbe-repo") { url in
    try initialize(url)
    try Data("one\n".utf8).write(to: url.appendingPathComponent("a.txt"))
    try GitFixtureTemplate.git(["add", "-A"], in: url.path)
    try GitFixtureTemplate.git(["commit", "-qm", "init"], in: url.path)
  }

  private static func initialize(_ url: URL) throws {
    for args in [
      ["init", "-q", "-b", "main", "--ref-format=files"],
      ["config", "user.email", "t@example.com"], ["config", "user.name", "t"],
    ] {
      try GitFixtureTemplate.git(args, in: url.path)
    }
  }

  @discardableResult
  func addOrigin() -> String {
    let bare = dir.path + "-origin.git"
    XCTAssertTrue(git(["init", "-q", "--bare", "-b", "main", bare]).isSuccess)
    XCTAssertTrue(git(["remote", "add", "origin", bare]).isSuccess)
    XCTAssertTrue(git(["push", "-q", "-u", "origin", "main"]).isSuccess)
    return bare
  }

  func advanceOrigin(writing relativePath: String, _ text: String, onto branch: String = "main")
    throws
  {
    let other = dir.path + "-other-\(UUID().uuidString)"
    XCTAssertTrue(git(["clone", "-q", dir.path + "-origin.git", other]).isSuccess)
    for args in [
      ["config", "user.email", "o@example.com"], ["config", "user.name", "o"],
    ] {
      XCTAssertTrue(git(args, in: other).isSuccess)
    }
    try write(relativePath, text, in: other)
    XCTAssertTrue(git(["add", "-A"], in: other).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "from other"], in: other).isSuccess)
    XCTAssertTrue(git(["push", "-q", "origin", "HEAD:" + branch], in: other).isSuccess)
  }

  func addSubmodule(_ path: String, gitDirInWorkingTree: Bool = false) throws {
    let source = dir.path + "-\(path)"
    try write("t.txt", "t\n", in: source)
    let clone = gitDirInWorkingTree ? [["clone", "-q", source, path]] : []
    for args in [
      ["init", "-q", "-b", "main", source], ["-C", source, "add", "t.txt"],
      ["-C", source, "-c", "user.email=t@example.com", "-c", "user.name=t", "commit", "-qm", "t"],
    ] + clone + [
      ["-c", "protocol.file.allow=always", "submodule", "add", "-q", source, path],
      ["commit", "-qm", "add submodule"],
      ["-C", path, "config", "user.email", "t@example.com"],
      ["-C", path, "config", "user.name", "t"],
    ] {
      XCTAssertTrue(git(args).isSuccess, "\(args)")
    }
    var isDirectory: ObjCBool = false
    FileManager.default.fileExists(atPath: root + "/\(path)/.git", isDirectory: &isDirectory)
    XCTAssertEqual(isDirectory.boolValue, gitDirInWorkingTree, "前提: \(path) の git dir の置き場")
  }

  func head() -> String {
    git(["rev-parse", "HEAD"]).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  @discardableResult
  func git(_ args: [String], in cwd: String? = nil) -> GitRunner.Output {
    GitRunner.shared.runSync(args, cwd: cwd ?? dir.path)
  }

  func write(_ relativePath: String, _ text: String, in base: String? = nil) throws {
    let url = URL(fileURLWithPath: base ?? dir.path).appendingPathComponent(relativePath)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  func url(_ relativePath: String) -> URL {
    URL(fileURLWithPath: root).appendingPathComponent(relativePath).resolvingSymlinksInPath()
  }

  func addWorktree(_ name: String, branch: String) -> String {
    let path = dir.appendingPathComponent(name).path
    XCTAssertTrue(git(["worktree", "add", "-q", path, "-b", branch]).isSuccess)
    return GitWorktreeRoot.normalizedPath(path)
  }

  func open() throws -> GitRepo {
    var opened: GitRepo?
    let done = XCTestExpectation(description: "GitRepo.open")
    GitRepo.open(cwd: dir.path) {
      opened = $0.repo
      done.fulfill()
    }
    XCTWaiter().wait(for: [done], timeout: 20)
    return try XCTUnwrap(opened)
  }
}

@MainActor
final class WriteOutcome {
  private(set) var finished = false
  private(set) var failure: GitWriteFailure?
  private(set) var stagedFirst: Bool?
  private(set) var statusAtCompletion: GitStatus?
  private let files: RootFiles?

  init(_ files: RootFiles? = nil) {
    self.files = files
  }

  func receive(_ failure: GitWriteFailure?) {
    XCTAssertFalse(finished, "完了は 1 度だけ届く")
    finished = true
    self.failure = failure
    statusAtCompletion = files?.status
  }

  func receive(_ outcome: GitCommitOutcome) {
    if case .failed(_, let stagedFirst) = outcome { self.stagedFirst = stagedFirst }
    receive(outcome.failure)
  }
}

extension TempGitRepo {
  @MainActor
  func files(at root: String? = nil, runner: GitRunner = .shared) -> RootFiles {
    let files = RootFiles(root: root ?? self.root, runner: runner)
    pumpMain(until: { files.status != nil }, "status の初回取得")
    return files
  }
}
