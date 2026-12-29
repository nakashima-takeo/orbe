import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitRunnerStreamTests: OrbeTestCase {
  private let clock = ManualClock()
  private lazy var runner = GitRunner(clock: clock.waits)
  private var fixture: GitHangFixture!

  override func setUpWithError() throws {
    fixture = try GitHangFixture()
  }

  private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks = Data()
    private var output: GitRunner.Output?

    func receive(_ data: Data) { lock.withLock { chunks.append(data) } }

    func complete(_ output: GitRunner.Output) { lock.withLock { self.output = output } }

    var received: Data { lock.withLock { chunks } }
    var result: GitRunner.Output? { lock.withLock { output } }

    func awaitResult(timeout: TimeInterval) -> GitRunner.Output? {
      sleepUntil(timeout) { result != nil }
      return result
    }
  }

  private func stream(_ args: [String], cwd: String? = nil, into recorder: Recorder)
    -> GitRunner.Handle
  {
    runner.stream(
      args, cwd: cwd ?? fixture.root, onOutput: recorder.receive, completion: recorder.complete)
  }

  private func streamHangingCommit(body: String, into recorder: Recorder) throws -> GitRunner.Handle
  {
    try fixture.installHook("pre-commit", body: body)
    try "changed\n".write(
      toFile: (fixture.root as NSString).appendingPathComponent("a.txt"), atomically: true,
      encoding: .utf8)
    XCTAssertTrue(fixture.git(["add", "-A"]).isSuccess)
    let handle = stream(["commit", "-m", "blocked"], into: recorder)
    XCTAssertTrue(fixture.waitUntilHung(), "前提: hook の中で止まっている")
    return handle
  }

  func testEveryChunkArrivesInOrderAndNothingIsCollected() throws {
    let body = (0..<20_000).map { "line \($0)\n" }.joined()
    try body.write(
      toFile: (fixture.root as NSString).appendingPathComponent("big.txt"), atomically: true,
      encoding: .utf8)
    XCTAssertTrue(fixture.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(fixture.git(["commit", "-qm", "big"]).isSuccess)

    let recorder = Recorder()
    _ = stream(["show", "HEAD:big.txt"], into: recorder)
    let output = try XCTUnwrap(recorder.awaitResult(timeout: 20))

    XCTAssertEqual(String(bytes: recorder.received, encoding: .utf8), body, "塊は欠けず順に届く")
    XCTAssertEqual(output.ending, .completed)
    XCTAssertEqual(output.status, 0)
    XCTAssertEqual(output.stdout, Data(), "流した出力は溜めない")
  }

  func testASilentRunIsNotCutAndCompletesWhenItEnds() throws {
    let recorder = Recorder()
    let handle = try streamHangingCommit(body: fixture.waitingBody, into: recorder)
    defer { handle.cancel() }
    let run = try XCTUnwrap(clock.awaitSleeper(until: nil), "期限なしで眠る")
    clock.advance(by: 86_400)
    XCTAssertTrue(clock.isAsleep(run), "無出力が上限を超えても、待ち手は眠ったまま")

    fixture.release()
    let output = recorder.awaitResult(timeout: 20)
    XCTAssertEqual(output?.ending, .completed)
    XCTAssertEqual(output?.status, 0)
  }

  func testCancellingStopsTheRunAndReportsItWasCancelled() throws {
    let recorder = Recorder()
    let handle = try streamHangingCommit(body: fixture.pipeHoldingBody, into: recorder)
    handle.cancel()
    handle.cancel()
    let grace = clock.now + GitRunner.terminationGrace
    XCTAssertNotNil(clock.awaitSleeper(until: grace), "止めた後、猶予の期限で EOF を待つ")
    clock.advance(to: grace)
    let output = recorder.awaitResult(timeout: 10)
    XCTAssertTrue(fixture.grandchildIsAlive(), "前提: 孫が pipe を握っていて EOF は来ていない（猶予で返った）")
    XCTAssertEqual(output?.ending, .cancelled)
    XCTAssertEqual(output?.timedOut, false, "止めた実行を打ち切りと読ませない")
  }

  func testARunThatCannotStartReportsTheLaunchFailure() throws {
    let recorder = Recorder()
    _ = stream(["status"], cwd: fixture.dir.appendingPathComponent("gone").path, into: recorder)
    XCTAssertEqual(recorder.awaitResult(timeout: 10)?.ending, .launchFailed)
  }

  func testTheOutputHandlerIsReleasedWhenTheRunEnds() throws {
    final class Owner {}
    var owner: Owner? = Owner()
    weak let released = owner
    let finished = expectation(description: "completion")
    let handle = runner.stream(
      ["status", "--porcelain"], cwd: fixture.root,
      onOutput: { [owner] _ in _ = owner },
      completion: { _ in finished.fulfill() })
    owner = nil
    wait(for: [finished], timeout: 20)
    pumpMain(until: { released == nil }, "受け手が手放される")
    withExtendedLifetime(handle) {}
  }
}
