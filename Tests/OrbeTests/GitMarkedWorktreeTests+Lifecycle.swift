import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension GitMarkedWorktreeTests {
  @MainActor
  func testSimpleMarkedAddWorktreeCancellingDuringExcludeFailsAndDiscards() throws {
    let fixture = try GitHangFixture()
    let repo = try XCTUnwrap(try gitResult { GitRepo.open(cwd: fixture.root, completion: $0) }.repo)
    let fifo = fixture.dir.appendingPathComponent("include.fifo").path
    XCTAssertEqual(mkfifo(fifo, 0o600), 0)
    try fixture.installHook(
      "post-checkout",
      body: "git config --file \"\(fixture.root)/.git/config\" include.path \"\(fifo)\"\nexit 0")

    let path = "\(repo.mainWorktree)/.worktrees/simple-cancel"
    let handle = GitRunner.Handle()
    var result: GitMarkedWorktreeFailure<Never>??
    repo.addWorktree(
      GitMarkedWorktree(
        path: path, branch: "simple-cancel", commit: "main", mainWorktree: repo.mainWorktree,
        mark: mark),
      handle: handle
    ) { result = $0 }

    var writer: Int32 = -1
    defer { if writer >= 0 { close(writer) } }
    pumpMain(
      until: {
        writer = open(fifo, O_WRONLY | O_NONBLOCK)
        return writer >= 0
      },
      timeout: 10, "前提: applyWorktreeExclude (check-ignore) が FIFO を開いて待機している")
    let empty = fifo + "-empty"
    FileManager.default.createFile(atPath: empty, contents: nil)
    XCTAssertEqual(rename(empty, fifo), 0)
    handle.cancel()

    pumpMain(until: { result != nil }, timeout: 10)
    XCTAssertEqual(result, .some(.cancelled))
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    XCTAssertFalse(fixture.git(["worktree", "list", "--porcelain"]).stdoutText.contains(path))
    let exclude =
      (try? String(contentsOfFile: fixture.root + "/.git/info/exclude", encoding: .utf8)) ?? ""
    XCTAssertFalse(exclude.contains("/.worktrees/"))
  }

  @MainActor
  func testJobWorktreesCreateMissingFolderDoesNotAppendWorktreeExclude() throws {
    let fixture = try TempGitRepo()
    let repo = try fixture.open()
    let runId = UUID()
    let branch = JobWorktree.branch(job: "job", run: runId)
    let path = "\(repo.mainWorktree)/.worktrees/missing-sub"
    let head = fixture.git(["rev-parse", "HEAD"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let plan = JobWorktrees.Plan(
      run: runId, repo: repo,
      worktree: JobWorktree(
        state: .creating, repository: repo.mainWorktree, path: path, branch: branch,
        folder: "missing-sub", commit: head, fetchFailure: nil))

    let failure = try runJobWorktreesCreateExpectingFailure(plan)
    XCTAssertEqual(
      failure, JobWorktrees.Failure(reason: "commit \(head) has no folder \"missing-sub\""))
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    XCTAssertFalse(
      fixture.git(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"]).isSuccess)
    let exclude =
      (try? String(contentsOfFile: fixture.root + "/.git/info/exclude", encoding: .utf8)) ?? ""
    XCTAssertFalse(
      exclude.contains("/.worktrees/"),
      "requireFolder 失敗で破棄される worktree のパスを .git/info/exclude へ追記しない")
  }

  @MainActor
  func testJobWorktreesCreatePreAddFailuresKeepLostRegistrationAndMarkedWorktree() throws {
    let fixture = try TempGitRepo()
    let repo = try fixture.open()
    let head = fixture.git(["rev-parse", "HEAD"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)

    // 作成先の照合の失敗: 既存の欠損 worktree 管理フォルダを削除しない
    let lostForBranch = fixture.addWorktree("lost-branch", branch: "taken")
    try FileManager.default.removeItem(atPath: lostForBranch)
    let branchPlan = JobWorktrees.Plan(
      run: UUID(), repo: repo,
      worktree: JobWorktree(
        state: .creating, repository: repo.mainWorktree, path: lostForBranch, branch: "taken",
        folder: "", commit: head, fetchFailure: nil))
    let branchFailure = try runJobWorktreesCreateExpectingFailure(branchPlan)
    XCTAssertEqual(branchFailure.reason, occupiedReason(lostForBranch, by: "taken"))
    XCTAssertTrue(
      fixture.git(["worktree", "list", "--porcelain"]).stdoutText.contains(lostForBranch),
      "作成先の照合の失敗で既存の欠損 worktree 管理フォルダを誤削除しない")

    // 作成先の照合の失敗（欠損登録パスに通常ファイル競合）: 既存の欠損登録とファイルを残し、ブランチを作らない
    let lostForFolder = fixture.addWorktree("lost-folder", branch: "other-lost")
    try FileManager.default.removeItem(atPath: lostForFolder)
    try "keep\n".write(toFile: lostForFolder, atomically: true, encoding: .utf8)
    let folderRunId = UUID()
    let folderBranch = JobWorktree.branch(job: "job", run: folderRunId)
    let folderPlan = JobWorktrees.Plan(
      run: folderRunId, repo: repo,
      worktree: JobWorktree(
        state: .creating, repository: repo.mainWorktree, path: lostForFolder, branch: folderBranch,
        folder: "", commit: head, fetchFailure: nil))
    let folderFailure = try runJobWorktreesCreateExpectingFailure(folderPlan)
    XCTAssertEqual(folderFailure.reason, occupiedReason(lostForFolder, by: "other-lost"))
    XCTAssertEqual(
      folderFailure.left,
      ["\(lostForFolder) is left: it is not known to have been made by this run"])
    XCTAssertTrue(
      fixture.git(["worktree", "list", "--porcelain"]).stdoutText.contains(lostForFolder),
      "作成先の照合の失敗で既存の欠損 worktree 管理フォルダを誤削除しない")
    XCTAssertEqual(try String(contentsOfFile: lostForFolder, encoding: .utf8), "keep\n")
    XCTAssertFalse(
      fixture.git(["rev-parse", "--verify", "--quiet", "refs/heads/\(folderBranch)"]).isSuccess)

    // 作成先の照合の失敗（同一マークの既存 worktree）: 既存 worktree を削除しない
    let sameRunId = UUID()
    let existingPath = fixture.root + "-same-job-mark"
    XCTAssertNil(
      try gitResult {
        repo.addWorktree(
          GitMarkedWorktree(
            path: existingPath, branch: "first-job", commit: head, mainWorktree: repo.mainWorktree,
            mark: .job(run: sameRunId)),
          handle: .init(), completion: $0)
      })
    let secondBranch = JobWorktree.branch(job: "job-second", run: sameRunId)
    let sameMarkPlan = JobWorktrees.Plan(
      run: sameRunId, repo: repo,
      worktree: JobWorktree(
        state: .creating, repository: repo.mainWorktree, path: existingPath, branch: secondBranch,
        folder: "", commit: head, fetchFailure: nil))
    let sameMarkFailure = try runJobWorktreesCreateExpectingFailure(sameMarkPlan)
    XCTAssertEqual(sameMarkFailure.reason, occupiedReason(existingPath, by: "first-job"))
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: existingPath), .intact)
    XCTAssertFalse(
      fixture.git(["rev-parse", "--verify", "--quiet", "refs/heads/\(secondBranch)"]).isSuccess)
  }

  private func occupiedReason(_ path: String, by branch: String) -> String {
    "could not create the worktree: destination \(path) is already used by an existing worktree "
      + "(\(branch))"
  }

  @MainActor
  private func runJobWorktreesCreateExpectingFailure(
    _ plan: JobWorktrees.Plan
  ) throws -> JobWorktrees.Failure {
    var failure: JobWorktrees.Failure?
    var succeeded = false
    Task { @MainActor in
      do {
        try await JobWorktrees().create(plan, handle: .init())
        succeeded = true
      } catch let err as JobWorktrees.Failure {
        failure = err
      } catch {
        XCTFail("unexpected error: \(error)")
      }
    }
    pumpMain(until: { failure != nil || succeeded }, timeout: 20)
    XCTAssertFalse(succeeded)
    return try XCTUnwrap(failure)
  }
}
