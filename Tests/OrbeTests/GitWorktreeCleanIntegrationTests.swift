import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitWorktreeCleanIntegrationTests: OrbeTestCase {
  var dir: URL!
  var repo: GitRepo!

  override func setUpWithError() throws {
    dir = TestScratch.caseDir.appendingPathComponent("repo")
    try TempGitRepo.place(at: dir)
    repo = try open()
  }

  func testWorktreeIsCleanIgnoresShowUntrackedFilesSetting() throws {
    let path = dir.appendingPathComponent("wt").path
    XCTAssertTrue(git(["worktree", "add", "-q", path, "-b", "feat/wt"]).isSuccess)
    XCTAssertTrue(
      GitRunner.shared.runSync(["config", "status.showUntrackedFiles", "no"], cwd: path).isSuccess)
    try "note".write(
      toFile: (path as NSString).appendingPathComponent("memo.txt"), atomically: true,
      encoding: .utf8)

    XCTAssertTrue(
      GitRunner.shared.runSync(["status", "--porcelain"], cwd: path).stdoutText.isEmpty,
      "前提: 設定どおりなら素の status は未追跡ファイルを出さない")
    XCTAssertFalse(try isClean(path), "設定に関わらず未追跡ファイルは dirty と出る")
  }

  func testUnknownStateFallsToUnsafeSide() throws {
    XCTAssertFalse(
      try isClean(dir.appendingPathComponent("nowhere").path), "存在しないパスは clean と名乗らない")
    XCTAssertNil(try containment("no-such-branch"), "判定できなければ nil（取り込み済みの証明とは別）")
  }

  func testRemoveWorktreeDropsAdministrativeDirectory() throws {
    let path = dir.appendingPathComponent("wt").path
    XCTAssertTrue(git(["worktree", "add", "-q", path, "-b", "feat/wt"]).isSuccess)
    let admin = (repo.commonDir as NSString).appendingPathComponent("worktrees/wt")
    XCTAssertTrue(FileManager.default.fileExists(atPath: admin), "前提: 管理ディレクトリがある")

    XCTAssertNil(try remove(path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: admin), "管理ディレクトリごと消える")
  }

  func testSubmoduleWorktreeNeedsForce() throws {
    try addSubmodule()
    let path = dir.appendingPathComponent("wt").path
    XCTAssertTrue(git(["worktree", "add", "-q", path, "-b", "feat/wt"]).isSuccess)
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["-c", "protocol.file.allow=always", "submodule", "update", "--init", "-q", "sub"],
        cwd: path
      ).isSuccess, "前提: worktree 側で submodule を初期化する")
    XCTAssertTrue(try isClean(path), "前提: 作業ツリーは clean")

    XCTAssertFalse(
      git(["worktree", "remove", path]).isSuccess, "clean でも素の remove は submodule を理由に拒否する")
    XCTAssertNil(try remove(path), "--force なら消える")
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
  }

  func testDeleteBranchRemovesUnmergedBranch() throws {
    XCTAssertTrue(git(["checkout", "-q", "-b", "feat/gone"]).isSuccess)
    try write("b.txt", "1")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "c1"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "main"]).isSuccess)
    let tip = git(["rev-parse", "feat/gone"]).stdoutText.trimmingCharacters(
      in: .whitespacesAndNewlines)

    for missing in ["", " \t\n"] {
      let failure = try deleteBranch("feat/gone", expecting: missing)
      XCTAssertEqual(
        failure, GitWorktreeCleanFailure(log: "missing expected branch tip", timedOut: false))
      XCTAssertEqual(git(["rev-parse", "refs/heads/feat/gone"]).stdoutText, tip + "\n")
    }
    XCTAssertNil(try deleteBranch("feat/gone", expecting: tip))
    XCTAssertFalse(git(["branch"]).stdoutText.contains("feat/gone"), "未取り込みでも到達性を問わず消える")
  }

  @discardableResult
  func git(_ args: [String]) -> GitRunner.Output {
    GitRunner.shared.runSync(args, cwd: dir.path)
  }

  func write(_ name: String, _ text: String) throws {
    try text.write(
      toFile: (dir.path as NSString).appendingPathComponent(name), atomically: true, encoding: .utf8
    )
  }

  private func open() throws -> GitRepo {
    var opened: GitRepo?
    let done = expectation(description: "GitRepo.open")
    GitRepo.open(cwd: dir.path) {
      opened = $0.repo
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return try XCTUnwrap(opened)
  }

  func makeSquashMergedBranch() throws {
    XCTAssertTrue(git(["checkout", "-q", "-b", "feat/squash"]).isSuccess)
    try write("b.txt", "1")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "c1"]).isSuccess)
    try write("b.txt", "12")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "c2"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "main"]).isSuccess)
    XCTAssertTrue(git(["merge", "--squash", "feat/squash"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "squash"]).isSuccess)
  }

  func addOrigin(pushing branches: [String]) throws {
    try addRemote(named: "origin", pushing: branches)
  }

  func addRemote(named name: String, pushing branches: [String]) throws {
    let remote = try remoteDir(named: name)
    XCTAssertTrue(
      GitRunner.shared.runSync(["init", "-q", "--bare", remote.path], cwd: remote.path).isSuccess)
    XCTAssertTrue(git(["remote", "add", name, remote.path]).isSuccess)
    XCTAssertTrue(git(["push", "-q", name] + branches).isSuccess)
    XCTAssertTrue(git(["fetch", "-q", name]).isSuccess)
  }

  private func remoteDir(named name: String) throws -> URL {
    let url = TestScratch.caseDir.appendingPathComponent("\(name).git")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func addSubmodule() throws {
    let sub = dir.appendingPathComponent("subrepo")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let subGit = { (args: [String]) in GitRunner.shared.runSync(args, cwd: sub.path) }
    XCTAssertTrue(subGit(["init", "-q", "-b", "main"]).isSuccess)
    XCTAssertTrue(subGit(["config", "user.email", "t@example.com"]).isSuccess)
    XCTAssertTrue(subGit(["config", "user.name", "t"]).isSuccess)
    try "s".write(
      toFile: (sub.path as NSString).appendingPathComponent("s.txt"), atomically: true,
      encoding: .utf8)
    XCTAssertTrue(subGit(["add", "-A"]).isSuccess)
    XCTAssertTrue(subGit(["commit", "-qm", "sub"]).isSuccess)

    XCTAssertTrue(
      git([
        "-c", "protocol.file.allow=always", "submodule", "add", "-q", sub.path, "sub",
      ]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "add submodule"]).isSuccess)
  }

  private func deleteBranch(_ name: String, expecting oid: String) throws
    -> GitWorktreeCleanFailure?
  {
    var failure: GitWorktreeCleanFailure?
    let done = expectation(description: "deleteBranch")
    repo.deleteBranch(name: name, expectedOid: oid) {
      failure = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return failure
  }

  func containment(_ branch: String, targets: [String] = ["main"]) throws
    -> GitBranchContainment?
  {
    var value: GitBranchContainment?
    let done = expectation(description: "branchContainment")
    repo.branchContainment(branchOrCommit: branch, targets: targets) {
      value = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return value
  }

  private func isClean(_ path: String) throws -> Bool {
    var value = false
    let done = expectation(description: "worktreeIsClean")
    repo.worktreeIsClean(at: path) {
      value = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return value
  }

  private func remove(_ path: String) throws -> GitWorktreeCleanFailure? {
    var failure: GitWorktreeCleanFailure?
    let done = expectation(description: "removeWorktree")
    repo.removeWorktree(
      path: path,
      unless: { (_: GitWorktreeQueue.Lease, verdict: @escaping (Never?) -> Void) in verdict(nil) },
      completion: { removal in
        if case .failed(let reason) = removal { failure = reason }
        done.fulfill()
      })
    wait(for: [done], timeout: 20)
    return failure
  }

}
