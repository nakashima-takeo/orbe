import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実行の作業場と同じ名前のブランチか、同じ場所のフォルダを、使用者が作ったとき。
///
/// 壊れると何が起きるか: 使用者のブランチとファイルが、ジョブの片付けで消える。ジョブが、使用者の worktree を書き換える。
extension JobRunnerTests {
  /// 使用者が作るもの。
  private enum Rival: CaseIterable {
    case branch
    case folder
    case worktree

    func make(for worktree: JobWorktree, in repo: TempGitRepo) throws {
      switch self {
      case .branch: XCTAssertTrue(repo.git(["branch", worktree.branch]).isSuccess)
      case .folder: try repo.write("mine.txt", "mine\n", in: worktree.path)
      case .worktree:
        XCTAssertTrue(repo.git(["worktree", "add", "-q", "--detach", worktree.path]).isSuccess)
      }
    }

    /// 残したことの説明。
    func note(for worktree: JobWorktree) -> String {
      let left = self == .branch ? "branch \(worktree.branch)" : worktree.path
      return "\(left) is left: it is not known to have been made by this run"
    }
  }

  /// 使用者の作ったものだけが残っている。
  private func assertOnly(
    _ rival: Rival, isLeftOf worktree: JobWorktree, in repo: TempGitRepo,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let path = worktree.path
    XCTAssertEqual(hasBranch(worktree.branch, in: repo), rival == .branch, file: file, line: line)
    switch rival {
    case .branch:
      XCTAssertFalse(FileManager.default.fileExists(atPath: path), file: file, line: line)
    case .folder:
      XCTAssertEqual(
        try? FileManager.default.contentsOfDirectory(atPath: path), ["mine.txt"], file: file,
        line: line)
    case .worktree:
      XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: path), .intact, file: file, line: line)
    }
  }

  /// 消した作業場の代わりに `rival` を置く。
  private func replace(_ worktree: JobWorktree, with rival: Rival, in repo: TempGitRepo) throws {
    XCTAssertTrue(repo.git(["worktree", "remove", "--force", worktree.path]).isSuccess)
    XCTAssertTrue(repo.git(["branch", "-q", "-D", worktree.branch]).isSuccess)
    try rival.make(for: worktree, in: repo)
  }

  func occupyQueue(of repo: TempGitRepo) throws -> () -> Void {
    var leave: (() -> Void)?
    GitWorktreeQueue.enter(try repo.open().commonDir, handle: .init()) { leave = $0 }
    return try XCTUnwrap(leave)
  }

  func testThingsMadeWhileTheCreationWaitsAreNotTaken() throws {
    let repo = try openRepository()
    try register("job", Self.location("removeAlways"), steps: [Self.shell("a", "echo x > x")])
    for rival in Rival.allCases {
      let leave = try occupyQueue(of: repo)
      let id = try start("job")
      pumpMain(until: { (try? runner.store.worktree(of: id))?.state == .creating }, timeout: 20)
      let worktree = try worktree(of: id)
      try rival.make(for: worktree, in: repo)
      leave()

      let run = try ended(id)
      XCTAssertEqual(run.status, .failed)
      let reason = run.steps["a"]?.reason ?? ""
      XCTAssertTrue(reason.hasPrefix("could not create the worktree: "), reason)
      XCTAssertTrue(reason.hasSuffix("; " + rival.note(for: worktree)), reason)
      assertOnly(rival, isLeftOf: worktree, in: repo)
    }
  }

  func testCancellingWhileTheCreationWaitsEndsTheRunAtOnce() throws {
    let repo = try openRepository()
    let leave = try occupyQueue(of: repo)
    try register("job", Self.location(), steps: [Self.shell("a", "true")])
    let id = try start("job")
    pumpMain(until: { (try? runner.store.worktree(of: id))?.state == .creating }, timeout: 20)
    try runner.cancel(id)
    XCTAssertEqual(try ended(id).status, .cancelled)
    XCTAssertNil(try runner.store.worktree(of: id))
    leave()
    assertOnlyMain(in: repo.root)
  }

  /// 作成と片付けのどの時点で強制終了しても、使用者が次の起動の前に作ったものは残す。
  func testThingsMadeBeforeTheNextLaunchAreNotTaken() throws {
    let repo = try openRepository()
    let gate = try CommandGate()
    try register("job", Self.location("removeAlways"), steps: [Self.shell("a", gate.wait)])
    for state in ["creating", "ready", "removing"] {
      for rival in Rival.allCases {
        let id = try start("job")
        pumpMain(until: { runner.runs[id]?.directory != nil }, timeout: 20)
        let worktree = try worktree(of: id)
        try replace(worktree, with: rival, in: repo)
        let directory = state == "creating" ? "NULL" : "directory"
        try execute(
          "UPDATE runs SET worktree_state = '\(state)', directory = \(directory)"
            + " WHERE id = '\(id)'")
        runner.close()
        openRunner()

        let settled = try settledWorktree(of: id)
        XCTAssertEqual(settled.state, .removed, "\(state) \(rival)")
        XCTAssertEqual(settled.reason, rival.note(for: worktree), "\(state) \(rival)")
        assertOnly(rival, isLeftOf: worktree, in: repo)
      }
    }
  }

  func testThingsMadeWhileTheRemovalWaitsAreNotTaken() throws {
    let repo = try openRepository()
    for (index, rival) in Rival.allCases.enumerated() {
      let gate = try CommandGate("gate-\(index)")
      try register("job", Self.location("removeAlways"), steps: [Self.shell("a", gate.wait)])
      let id = try start("job")
      pumpMain(until: { runner.runs[id]?.directory != nil }, timeout: 20)
      let worktree = try worktree(of: id)
      let leave = try occupyQueue(of: repo)
      try gate.open()
      _ = try ended(id)
      XCTAssertTrue(holds(for: 0.5) { (try? self.worktree(of: id))?.state == .ready })
      try replace(worktree, with: rival, in: repo)
      leave()

      let settled = try settledWorktree(of: id)
      XCTAssertEqual(settled.state, .removed)
      XCTAssertEqual(settled.reason, rival.note(for: worktree))
      assertOnly(rival, isLeftOf: worktree, in: repo)
    }
  }

  /// 残した作業場の場所に使用者が作った worktree では、やり直さない。
  func testAWorktreeMadeInPlaceOfTheKeptOneIsNotReused() throws {
    let repo = try openRepository()
    try register("job", Self.location(), steps: [Self.shell("a", "false")])
    let id = try start("job")
    let kept = try settledWorktree(of: id)
    try replace(kept, with: .worktree, in: repo)

    for operation in [
      { _ = try self.runner.rerun(id) },
      { _ = try self.runner.forceSucceed(StepAddress(run: id, step: "a")) },
    ] {
      XCTAssertThrowsError(try operation()) {
        XCTAssertEqual(
          ($0 as? JobOperationError)?.reason,
          "the worktree of the run no longer exists; start a new run")
      }
    }
    assertOnly(.worktree, isLeftOf: kept, in: repo)
  }

  /// `post-checkout` フックが失敗すると、フックの名前と終了コードを理由にし、作った作業場を消す。
  func testAFailedHookIsNamedInTheReason() throws {
    let fixture = try GitHangFixture()
    folders[Self.workspace] = fixture.root
    openRunner()
    try register("job", Self.location(), steps: [Self.shell("a", "true")])
    let failure = "could not create the worktree: the post-checkout hook failed with exit code"
    for (body, reason) in [
      ("echo x > untracked\nexit 3", "\(failure) 3"), ("echo why\nexit 4", "\(failure) 4: why"),
    ] {
      try fixture.installHook("post-checkout", body: body)
      let id = try start("job")
      XCTAssertEqual(try ended(id).steps["a"]?.reason, reason)
      XCTAssertNil(try runner.store.worktree(of: id))
      assertOnlyMain(in: fixture.root)
    }
  }
}
