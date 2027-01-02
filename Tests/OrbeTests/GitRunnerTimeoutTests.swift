import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitRunnerTimeoutTests: OrbeTestCase {
  private let clock = ManualClock()
  private lazy var runner = GitRunner(clock: clock.waits)
  private var fixture: GitHangFixture!

  override func setUpWithError() throws {
    fixture = try GitHangFixture()
  }

  private final class Pending {
    var output: GitRunner.Output?
  }

  private func start(_ args: [String], cwd: String? = nil) -> Pending {
    let pending = Pending()
    let dir = cwd ?? fixture.root
    DispatchQueue.global(qos: .userInitiated).async { [runner] in
      let output = runner.runSync(args, cwd: dir)
      DispatchQueue.main.async { pending.output = output }
    }
    return pending
  }

  private func result(of pending: Pending, timeout: TimeInterval = 20) throws -> GitRunner.Output {
    pumpMain(until: { pending.output != nil }, timeout: timeout, "runSync が返る")
    return try XCTUnwrap(pending.output)
  }

  private func runSync(_ args: [String]) throws -> GitRunner.Output {
    try result(of: start(args))
  }

  private func expireIdleLimit(of pending: Pending) throws -> GitRunner.Output {
    fixture.expireIdleLimit(on: clock, until: { pending.output != nil })
    return try result(of: pending)
  }

  private func stageChange() throws {
    try "changed\n".write(
      toFile: (fixture.root as NSString).appendingPathComponent("a.txt"), atomically: true,
      encoding: .utf8)
    XCTAssertTrue(fixture.git(["add", "-A"]).isSuccess)
  }

  private var indexLockPath: String {
    (fixture.root as NSString).appendingPathComponent(".git/index.lock")
  }

  private func installHangingCleanFilter() throws {
    let filter = try fixture.installScript("hang-filter.sh", body: fixture.waitingBody)
    XCTAssertTrue(fixture.git(["config", "filter.hang.clean", filter]).isSuccess)
    try "*.big filter=hang\n".write(
      toFile: (fixture.root as NSString).appendingPathComponent(".gitattributes"),
      atomically: true, encoding: .utf8)
    try "payload\n".write(
      toFile: (fixture.root as NSString).appendingPathComponent("big.big"), atomically: true,
      encoding: .utf8)
  }

  private func waitForIndexLock(timeout: TimeInterval = 5) -> Bool {
    sleepUntil(timeout) { FileManager.default.fileExists(atPath: indexLockPath) }
  }

  private func cloneFromHangingRemote() throws -> (output: GitRunner.Output, dest: String) {
    let helper = try fixture.installScript("hang-remote.sh", body: fixture.waitingBody)
    let dest = fixture.dir.appendingPathComponent("clone-dst").path
    let pending = start(
      ["-c", "protocol.ext.allow=always", "clone", "--progress", "ext::\(helper)", dest],
      cwd: fixture.dir.path)
    XCTAssertTrue(fixture.waitUntilHung(), "前提: 相手が止まっている")
    return (try expireIdleLimit(of: pending), dest)
  }

  func testStreamingCommandIsNotStopped() throws {
    try fixture.installHook("pre-commit", body: fixture.streamingBody)
    try stageChange()
    let pending = start(["commit", "-m", "slow but alive"])
    XCTAssertTrue(fixture.waitUntilHung(), "前提: hook が出力の合図を待っている")
    let hung = try XCTUnwrap(
      clock.awaitSleeper(where: { $0.deadline != nil }), "前提: 無出力の上限で眠っている")
    let limit = try XCTUnwrap(hung.deadline) - clock.now

    XCTAssertEqual(clock.advance(by: limit * 3 / 4), 0, "前提: 上限の手前では起きない")
    let outputAt = clock.now
    let read = clock.readings
    fixture.tick()
    pumpMain(until: { self.clock.readings > read }, "hook の出力が届く")
    XCTAssertEqual(clock.advance(by: limit * 3 / 4), 1, "前提: 最初の期限は過ぎている")
    XCTAssertNotNil(
      clock.awaitSleeper(where: {
        $0.deadline.map { abs(($0 - outputAt) - limit) < 0.001 } ?? false
      }),
      "最後の出力から数え直した期限で眠り直す")

    fixture.release()
    let output = try result(of: pending)
    XCTAssertFalse(output.timedOut, "出力の後に上限が過ぎていないなら、最初からの経過が上限を超えても切ってはいけない")
    XCTAssertTrue(output.isSuccess, "完走した commit は成功する")
  }

  func testStoppedRunReturnsWhileGrandchildHoldsThePipes() throws {
    try fixture.installHook("pre-commit", body: fixture.pipeHoldingBody)
    try stageChange()
    let pending = start(["commit", "-m", "blocked"])
    XCTAssertTrue(fixture.waitUntilHung(), "前提: 孫が pipe を握ったまま、hook が止まっている")

    let grace = try XCTUnwrap(
      fixture.expireIdleLimitAwaitingGrace(on: clock), "打ち切りの後、猶予の期限で EOF を待つ")
    clock.advance(to: grace)
    let output = try result(of: pending)

    XCTAssertTrue(output.timedOut, "無出力のまま上限を過ぎたら打ち切る")
    XCTAssertFalse(output.isSuccess, "打ち切った実行を成功として扱ってはいけない")
    XCTAssertTrue(
      fixture.grandchildIsAlive(),
      "前提: 孫が pipe を握っていて EOF は来ていない（猶予で返った）")
  }

  func testAStoppedRunWaitsForGitToExit() throws {
    let (pending, exit) = try stopGitThatIgnoresTheSignal()
    XCTAssertEqual(clock.advance(to: exit + -1), 0)
    XCTAssertTrue(holds(for: 0.3) { pending.output == nil })
    fixture.release()
    let output = try result(of: pending)
    XCTAssertTrue(output.timedOut)
    XCTAssertTrue(output.exited)
  }

  func testAStoppedRunReturnsWhenGitDoesNotExit() throws {
    let (pending, exit) = try stopGitThatIgnoresTheSignal()
    clock.advance(to: exit)
    let grace = try XCTUnwrap(clock.awaitSleeper(where: { $0.deadline != nil })?.deadline)
    clock.advance(to: grace)
    let output = try result(of: pending)
    XCTAssertTrue(output.timedOut)
    XCTAssertFalse(output.exited)
    fixture.release()
  }

  private func stopGitThatIgnoresTheSignal() throws -> (Pending, exit: WaitClock.Instant) {
    let script = try fixture.installScript(
      "stubborn.sh", body: "trap '' TERM\n\(fixture.waitingBody)")
    let pending = start(["-c", "alias.stubborn=!\(script)", "stubborn"])
    XCTAssertTrue(fixture.waitUntilHung())
    let idle = try XCTUnwrap(clock.awaitSleeper(where: { $0.deadline != nil })?.deadline)
    clock.advance(to: idle)
    let exit = try XCTUnwrap(clock.awaitSleeper(where: { $0.deadline != nil })?.deadline)
    XCTAssertEqual(exit - idle, 60, accuracy: 0.001)
    return (pending, exit)
  }

  func testStoppedCloneLeavesNoDestination() throws {
    let result = try cloneFromHangingRemote()

    XCTAssertTrue(result.output.timedOut)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: result.dest), "作りかけの clone 先を残さない")
  }

  func testStoppedIndexWriteLeavesNoIndexLock() throws {
    try installHangingCleanFilter()

    let pending = start(["add", "--", "big.big"])
    XCTAssertTrue(fixture.waitUntilHung(), "前提: clean フィルタがハングしている")
    XCTAssertTrue(
      waitForIndexLock(), "前提: このとき index.lock が握られている（偽ならこのテストは何も測らない）")

    XCTAssertTrue(try expireIdleLimit(of: pending).timedOut)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: indexLockPath),
      "SIGTERM を受けた git が lock を掃除する。残ると以後この repo への書き込みが全部 fatal になる")
    XCTAssertTrue(try runSync(["status", "--porcelain"]).isSuccess, "後続の git 操作が通る")
  }

  @MainActor
  func testStoppedWorktreeAddSucceedsWhenTheWorktreeExists() throws {
    try fixture.installHook("post-checkout", body: fixture.waitingBody)
    var repo: GitRepo?
    let opened = expectation(description: "GitRepo.open")
    GitRepo.open(cwd: fixture.root, runner: runner) {
      repo = $0.repo
      opened.fulfill()
    }
    wait(for: [opened], timeout: 10)

    var failure: GitFailure??
    try XCTUnwrap(repo).addWorktree(
      path: fixture.worktreePath, base: "main",
      newBranch: GitNewBranch(name: "hang", tracksBase: false), mainWorktree: fixture.root
    ) { failure = $0 }
    XCTAssertTrue(fixture.pumpUntilHung(), "post-checkout フックの開始待ち")
    fixture.expireIdleLimit(on: clock, until: { failure != nil })

    XCTAssertEqual(failure, .some(nil), "実体があるなら成功として返す")
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: (fixture.worktreePath as NSString).appendingPathComponent(".git")),
      "前提: hook が返らなくても worktree は出来上がっている")
    XCTAssertTrue(
      GitRunner.shared.runSync(["status", "--porcelain"], cwd: fixture.worktreePath).isSuccess,
      "出来上がった worktree はそのまま使える")
  }

  func testSuccessfulRunReturnsWhileGrandchildHoldsThePipes() throws {
    try fixture.installHook("pre-commit", body: fixture.daemonizingBody)
    try stageChange()
    let pending = start(["commit", "-m", "daemonizing hook"])
    XCTAssertTrue(fixture.waitUntilHung(), "前提: 孫が pipe を握ったまま、hook が止まっている")
    let idle = try XCTUnwrap(
      clock.awaitSleeper(where: { $0.deadline != nil })?.deadline, "前提: 無出力の上限で眠っている")

    fixture.release()
    let grace = try XCTUnwrap(
      clock.awaitSleeper(where: { $0.deadline.map { $0 < idle } ?? false })?.deadline,
      "git の終了の後、無出力の上限より手前の期限で EOF を待つ")
    clock.advance(to: grace)
    let output = try result(of: pending)

    XCTAssertTrue(output.isSuccess, "前提: hook は成功で返るので commit も成功する")
    XCTAssertFalse(output.timedOut, "打ち切っていない——終了後に EOF を諦めただけ")
    XCTAssertTrue(
      fixture.grandchildIsAlive(), "孫（テストの終わりまで生きる）の寿命に待ちを縛られない（EOF は来ていない）")
  }

  func testFailureReasonSplitsProgressOnCarriageReturns() {
    let stderr = """
      Cloning into 'repo'...\n\
      remote: Enumerating objects: 202, done.\n\
      Receiving objects:  50% (101/202)\r\
      Receiving objects: 100% (202/202), 12.00 KiB | 12.00 MiB/s, done.\r\
      fatal: could not create work tree dir 'repo': Permission denied\n
      """

    let reason = GitRepo.essentialFailureReason(stderr)

    XCTAssertEqual(reason, "fatal: could not create work tree dir 'repo': Permission denied")
  }

  func testCloneFailureReturnsOnlyTheEssentialReason() throws {
    let url = "ext::\(try fixture.installScript("unused.sh", body: fixture.waitingBody))"
    var failure: GitFailure??
    GitRepo.clone(url: url, dest: fixture.dir.appendingPathComponent("dst").path, runner: runner) {
      failure = $0
    }
    pumpMain(until: { failure != nil }, timeout: 20, "clone が失敗で返る")

    guard case .reason(let reason) = try XCTUnwrap(failure ?? nil) else {
      return XCTFail("git が理由を言っている失敗なので .message で返る")
    }
    XCTAssertTrue(reason.contains("fatal:"), "実質的な理由は残す: \(reason)")
    XCTAssertFalse(reason.contains("Cloning into"), "git の前口上は落とす: \(reason)")
    XCTAssertEqual(reason.split(separator: "\n").count, 1, "1 行の理由になる: \(reason)")
  }

  func testNormalRunCollectsCompleteOutput() throws {
    let line = String(repeating: "y", count: 120) + "\n"
    let body = String(repeating: line, count: 2000)
    try body.write(
      toFile: (fixture.root as NSString).appendingPathComponent("big.txt"), atomically: true,
      encoding: .utf8)
    XCTAssertTrue(fixture.git(["add", "-A"]).isSuccess)

    let output = GitRunner.shared.runSync(["diff", "--cached"], cwd: fixture.root)

    XCTAssertTrue(output.isSuccess)
    XCTAssertFalse(output.timedOut)
    XCTAssertEqual(
      output.stdoutText.components(separatedBy: "+" + line).count - 1, 2000,
      "追加行が 1 行も欠けない")
  }
}
