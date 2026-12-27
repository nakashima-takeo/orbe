import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class GitWorktreeTimeoutTests: OrbeTestCase {
  private let clock = ManualClock()
  private var fixture: GitHangFixture!
  private var repo: GitRepo!

  override func setUpWithError() throws {
    fixture = try GitHangFixture()
    repo = try XCTUnwrap(
      try gitResult {
        GitRepo.open(cwd: fixture.root, runner: GitRunner(clock: clock.waits), completion: $0)
      })
  }

  func testCheckoutProgressKeepsTheCreationRunning() throws {
    TestEnvironment.set(["GIT_PROGRESS_DELAY": "0"])
    let count = fixture.dir.appendingPathComponent("count").path
    let smudge = try fixture.installScript(
      "smudge.sh",
      body: """
        echo x >> "\(count)"
        : > "\(fixture.started)"
        end=$(( $(date +%s) + 60 ))
        while [ ! -f "\(fixture.dir.path)/tick-$(grep -c x "\(count)")" ] \\
          && [ ! -f "\(fixture.sentinel)" ] && [ -d "\(fixture.dir.path)" ] \\
          && [ "$(date +%s)" -lt "$end" ]; do
          sleep 0.05
        done
        cat
        """)
    let path = fixture.worktreePath
    for name in ["b.slow", "c.slow", "d.slow"] {
      try "x\n".write(toFile: fixture.root + "/" + name, atomically: true, encoding: .utf8)
    }
    try "*.slow filter=slow\n".write(
      toFile: fixture.root + "/.gitattributes", atomically: true, encoding: .utf8)
    for args in [
      ["add", "-A"], ["commit", "-qm", "slow"], ["config", "filter.slow.smudge", smudge],
    ] { XCTAssertTrue(fixture.git(args).isSuccess, "\(args)") }

    var failure: GitFailure??
    repo.addWorktree(
      path: path, base: "main", newBranch: GitNewBranch(name: "slow", tracksBase: false),
      mainWorktree: fixture.root
    ) { failure = $0 }
    XCTAssertTrue(fixture.pumpUntilHung())
    let hung = try XCTUnwrap(clock.awaitSleeper(where: { $0.deadline != nil }))
    let limit = try XCTUnwrap(hung.deadline) - clock.now
    clock.advance(by: limit * 3 / 4)
    let outputAt = clock.now
    let read = clock.readings
    fixture.tick()
    pumpMain(until: { clock.readings > read }, "checkout の進捗が届く")
    clock.advance(by: limit * 3 / 4)
    XCTAssertNotNil(
      clock.awaitSleeper(where: {
        $0.deadline.map { abs(($0 - outputAt) - limit) < 0.001 } ?? false
      }))
    fixture.release()
    pumpMain(until: { failure != nil }, timeout: 20)
    XCTAssertEqual(failure, .some(nil))
    XCTAssertTrue(
      GitRunner.shared.runSync(["status", "--porcelain"], cwd: path).stdoutText.isEmpty)
  }

  func testAMarkedCreationFailsWhenTheHookIsStopped() throws {
    try fixture.installHook("post-checkout", body: fixture.waitingBody)
    var failure: GitFailure??
    repo.addWorktree(
      GitMarkedWorktree(
        path: fixture.worktreePath, branch: "made", commit: "main", mainWorktree: fixture.root,
        mark: GitCreationMark(creator: "test")),
      handle: .init()
    ) { failure = $0 }
    XCTAssertTrue(fixture.pumpUntilHung())
    fixture.expireIdleLimit(on: clock, until: { failure != nil })
    XCTAssertEqual(failure, .hookTimedOut("post-checkout"))
    XCTAssertEqual(
      JobWorktrees.text(.hookTimedOut("post-checkout")),
      "the post-checkout hook was stopped after printing nothing for 120 seconds")
  }

  func testRemovingIsNotStoppedHoweverLongItTakes() throws {
    let mark = GitCreationMark(creator: "test")
    let path = fixture.worktreePath
    let removals: [(@escaping (Bool) -> Void) -> Void] = [
      { [repo] done in
        repo?.removeWorktree(
          path: path,
          unless: { (_: GitWorktreeQueue.Lease, verdict: @escaping (Never?) -> Void) in verdict(nil)
          },
          completion: { if case .removed = $0 { done(true) } else { done(false) } })
      },
      { [repo] done in
        repo?.discardWorktree(path: path, mark: mark, gitHasWritten: false) {
          done($0 == .discarded)
        }
      },
    ]
    for (index, remove) in removals.enumerated() {
      XCTAssertNil(
        try gitResult {
          repo.addWorktree(
            GitMarkedWorktree(
              path: path, branch: "made-\(index)", commit: "main", mainWorktree: fixture.root,
              mark: mark),
            handle: .init(), completion: $0)
        })
      let release = try holdReadingSettings()
      var isRemoved: Bool?
      remove { isRemoved = $0 }
      let waiting = try XCTUnwrap(clock.awaitSleeper(until: nil), "\(index)")
      clock.advance(by: 3600)
      XCTAssertTrue(clock.isAsleep(waiting))
      XCTAssertNil(isRemoved)
      try release()
      pumpMain(until: { isRemoved != nil }, timeout: 20)
      XCTAssertEqual(isRemoved, true)
      XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }
  }

  private func holdReadingSettings() throws -> () throws -> Void {
    let pipe = fixture.dir.appendingPathComponent("settings").path
    try? FileManager.default.removeItem(atPath: pipe)
    XCTAssertEqual(mkfifo(pipe, 0o600), 0)
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["config", "--file", fixture.root + "/.git/config", "include.path", pipe], cwd: "/"
      ).isSuccess)
    return {
      let writer = open(pipe, O_RDWR | O_NONBLOCK)
      XCTAssertGreaterThanOrEqual(writer, 0)
      let empty = pipe + "-empty"
      FileManager.default.createFile(atPath: empty, contents: nil)
      XCTAssertEqual(rename(empty, pipe), 0)
      close(writer)
    }
  }
}
