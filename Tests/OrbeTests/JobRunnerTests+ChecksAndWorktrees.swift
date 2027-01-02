import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  private enum Way: String, CaseIterable {
    case skip
    case queue
    case called
    case reopened
  }

  func testTheJobIsNotStartedAgainByMakingAndRemovingItsWorktree() throws {
    var now = Self.at("08:00")
    let repo = try openRepository { now }
    let queueKey = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: repo.root, completion: $0) }.repo
    )
    .worktreeQueueKey
    for way in Way.allCases {
      let job = way.rawValue
      let gate = try CommandGate("\(job)-gate")
      let steps = [Self.shell("a", "pwd; \(gate.wait)")]
      let trigger = watch(["shell": "pwd; git branch; git worktree list; cat '\(path(job))'"])
      let fields: JobFields = [
        "triggers": [trigger], "concurrency": ["kind": way == .queue ? "queue" : "skip"],
      ]
      try write("1", to: job)
      if way == .called {
        try register("inner", Self.location(), steps: steps)
        try register(job, fields, steps: [Self.subjob("a", "inner")])
      } else {
        try register(job, fields.merging(Self.location()) { $1 }, steps: steps)
      }
      check(job)
      now += 60
      try write("2", to: job)
      check(job)
      pumpMain(until: { runner.worktrees.values.contains { $0.state == .ready } }, timeout: 20)
      let run = try XCTUnwrap(runner.worktrees.keys.first)
      var leave: (() -> Void)?
      GitWorktreeQueue.enter(queueKey, handle: .init()) { _, done in leave = done }
      try gate.open()
      XCTAssertEqual(try settledRuns(of: job).map(\.status), [.succeeded], job)

      if way == .reopened {
        runner.close()
        openRunner { now }
      }
      now += 60
      runner.tick()
      XCTAssertTrue(runner.checks.isEmpty, "\(job): 片付ける前に確かめた")
      leave?()
      assertRemoved(try settledWorktree(of: run), from: repo)
      for _ in 0..<2 {
        check(job)
        now += 60
      }

      XCTAssertEqual(try runs(of: job).map(\.status), [.succeeded], job)
      XCTAssertEqual(try stored(run).result("a")?.output, try stored(run).directory, job)
      XCTAssertNotEqual(try stored(run).directory, repo.root)
      let payload = try XCTUnwrap(runs(of: job).first?.inputs.payload).compactText
      XCTAssertTrue(payload.contains("\(repo.root)\\n"), "\(job): \(payload)")
      try runner.setEnabled(false, JobStoreTests.key(job))
    }
  }

  func testWatchingGoesOnWhileACleanupWaitsInAnotherRepository() throws {
    var now = Self.at("08:00")
    let repo = try openRepository { now }
    let busy = try TempGitRepo()
    let workspace = UUID()
    folders[workspace] = busy.root
    let gate = try CommandGate()
    try register("waiting", Self.location(), steps: [Self.shell("a", gate.wait)], in: workspace)
    let waiting = try runner.start(JobKey(workspace: workspace, id: "waiting"))
    pumpMain(until: { runner.runs[waiting]?.directory != nil }, timeout: 20)
    let leave = try occupyQueue(of: busy)
    try gate.open()
    XCTAssertEqual(try ended(waiting).status, .succeeded)

    try write("1")
    try register(
      "job", Self.location().merging(["triggers": [watch()]]) { $1 },
      steps: [Self.shell("a", "true")])
    check()
    now += 60
    try write("2")
    check()
    let run = try XCTUnwrap(settledRuns(of: "job").first)
    assertRemoved(try settledWorktree(of: run.id), from: repo)
    now += 60
    check()

    XCTAssertEqual(try worktree(of: waiting).state, .ready)
    leave()
    assertRemoved(try settledWorktree(of: waiting), from: busy)
  }

  func testWatchingGoesOnWhenTheWorktreeCannotBeRemoved() throws {
    enum Obstacle: String, CaseIterable {
      case untracked = "echo x > new.txt"
      case readOnly = "chmod 500 sub"
      case unsaved = "true"
    }
    var now = Self.at("08:00")
    let repo = try TempGitRepo()
    try repo.write("sub/b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "sub"]).isSuccess)
    folders[Self.workspace] = repo.root
    openRunner(isTimed: true) { now }
    let queueKey = try repo.open().worktreeQueueKey
    for obstacle in Obstacle.allCases {
      let job = "\(obstacle)".lowercased()
      let gate = try CommandGate("\(job)-gate")
      try write("1", to: job)
      try register(
        job,
        Self.location().merging([
          "triggers": [watch(["shell": "cat '\(path(job))'"])], "concurrency": ["kind": "queue"],
        ]) { $1 },
        steps: [Self.shell("a", "\(obstacle.rawValue); \(gate.wait)")])
      check(job)
      now += 60
      try write("2", to: job)
      check(job)
      pumpMain(until: { runner.worktrees.values.contains { $0.state == .ready } }, timeout: 20)
      let run = try XCTUnwrap(runner.worktrees.keys.first)
      if obstacle == .unsaved {
        try execute(
          "CREATE TRIGGER removing BEFORE UPDATE OF worktree_state ON runs"
            + " WHEN NEW.worktree_state = 'removing' BEGIN SELECT RAISE(ABORT, 'full'); END")
      }
      var leave: (() -> Void)?
      GitWorktreeQueue.enter(queueKey, handle: .init()) { _, done in leave = done }
      try gate.open()
      _ = try ended(run)
      try write("3", to: job)
      now += 60
      leave?()
      if obstacle == .unsaved {
        pumpMain(until: { runner.cancelReclaimRetry != nil }, timeout: 20)
        runner.tick()
        XCTAssertTrue(runner.checks.isEmpty, "片付ける前に確かめた")
        try execute("DROP TRIGGER removing")
        clock.advance(by: JobRunner.saveRetryInterval)
      }

      let settled = try settledWorktree(of: run)
      XCTAssertEqual(settled.state, obstacle == .unsaved ? .removed : .kept, settled.note ?? "")
      pumpMain(
        until: { (try? runs(of: job).count) == 2 }, timeout: 20, "\(obstacle): 監視が止まった")
      XCTAssertEqual(
        try settledRuns(of: job).map(\.status), [.succeeded, .succeeded], "\(obstacle)")
      try runner.setEnabled(false, JobStoreTests.key(job))
      for run in try runs(of: job) {
        chmod(try settledWorktree(of: run.id).path + "/sub", 0o700)
      }
    }
  }
}
