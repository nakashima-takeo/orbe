import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class RootFilesWriteStopTests: OrbeTestCase {
  private var fixture: GitHangFixture!
  private let clock = ManualClock()

  override func setUpWithError() throws {
    fixture = try GitHangFixture()
    addTeardownBlock { [fixture] in fixture?.release() }
  }

  private var root: String { GitWorktreeRoot.normalizedPath(fixture.root) }

  private var indexLock: String { root + "/.git/index.lock" }

  private func managed() -> RootFiles {
    let files = RootFiles(root: root, runner: GitRunner(clock: clock.waits))
    pumpMain(until: { files.status != nil }, "status の初回取得")
    return files
  }

  private func stageChange() throws {
    try "changed\n".write(toFile: root + "/a.txt", atomically: true, encoding: .utf8)
    XCTAssertTrue(fixture.git(["add", "a.txt"]).isSuccess)
  }

  private func assertStopped(
    _ write: RootFiles.Write, _ outcome: WriteOutcome, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertTrue(fixture.pumpUntilHung(), "前提: 止まっている", file: file, line: line)
    assertNotTimedOut(file: file, line: line)
    write.cancel()
    write.cancel()
    pumpMain(until: { outcome.finished }, timeout: 10, "止めたら返る", file: file, line: line)
    XCTAssertEqual(outcome.failure, .cancelled, file: file, line: line)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: indexLock), "index.lock を残さない", file: file, line: line)
    XCTAssertTrue(
      fixture.git(["status", "--porcelain"]).isSuccess, "後続の git が通る", file: file, line: line)
  }

  private func assertNotTimedOut(file: StaticString = #filePath, line: UInt = #line) {
    guard let write = clock.awaitSleeper(until: nil) else {
      return XCTFail("書き込みの待ち手は期限なしで眠る", file: file, line: line)
    }
    clock.advance(by: 86_400)
    XCTAssertTrue(
      clock.isAsleep(write), "打ち切りの上限を過ぎるまで時刻を進めても、書き込みの待ち手は眠ったまま", file: file,
      line: line)
  }

  func testStoppingAHangingStage() throws {
    let filter = try fixture.installScript("hang-filter.sh", body: fixture.waitingBody)
    XCTAssertTrue(fixture.git(["config", "filter.hang.clean", filter]).isSuccess)
    try "*.big filter=hang\n".write(
      toFile: root + "/.gitattributes", atomically: true, encoding: .utf8)
    try "payload\n".write(toFile: root + "/big.big", atomically: true, encoding: .utf8)
    let files = managed()
    let outcome = WriteOutcome()
    let write = files.stage(
      [GitStatus.Row(path: "big.big", originalPath: nil)], completion: outcome.receive)
    assertStopped(write, outcome)
  }

  func testStoppingAHangingPush() throws {
    let bare = fixture.dir.appendingPathComponent("origin.git").path
    XCTAssertTrue(fixture.git(["init", "-q", "--bare", bare]).isSuccess)
    XCTAssertTrue(fixture.git(["remote", "add", "origin", bare]).isSuccess)
    try fixture.installHook(
      "pre-push", body: "echo 'checking before push' >&2\n" + fixture.waitingBody)
    let files = managed()
    let outcome = WriteOutcome()
    var progress: [String] = []
    let write = files.push(onProgress: { progress.append($0) }, completion: outcome.receive)
    pumpMain(until: { progress.contains("checking before push") }, "進捗の行が途中で届く")
    assertStopped(write, outcome)
  }

  func testWritesAreNotTimedOutButObservationIs() throws {
    try fixture.installHook("pre-commit", body: fixture.waitingBody)
    try stageChange()
    let files = managed()
    let outcome = WriteOutcome()
    let write = files.commit(
      message: "slow hook", content: .staged("a.txt"), completion: outcome.receive)
    XCTAssertTrue(fixture.pumpUntilHung())
    let writing = try XCTUnwrap(clock.awaitSleeper(until: nil), "書き込みの待ち手は期限なしで眠る")

    let smudging = fixture.dir.appendingPathComponent("smudging").path
    let smudge = try fixture.installScript(
      "smudge.sh", body: fixture.waitingBody(marking: smudging))
    XCTAssertTrue(fixture.git(["config", "filter.slow.smudge", smudge]).isSuccess)
    try "*.txt filter=slow\n".write(
      toFile: root + "/.gitattributes", atomically: true, encoding: .utf8)
    var version: GitVersionText?
    files.repo?.version(of: "a.txt", atCommit: "HEAD") { version = $0 }
    pumpMain(
      until: { FileManager.default.fileExists(atPath: smudging) }, "前提: 観測が smudge で止まっている")
    fixture.expireIdleLimitAndGrace(on: clock, until: { version != nil })
    XCTAssertEqual(version, .failed, "観測は打ち切られて返る")
    XCTAssertTrue(clock.isAsleep(writing), "打ち切りの上限を過ぎても、書き込みの待ち手は眠ったまま")

    write.cancel()
    pumpMain(until: { outcome.finished }, timeout: 10)
    XCTAssertEqual(outcome.failure, .cancelled)
  }

  func testAnUnattendedFetchIsTimedOut() throws {
    let helper = try fixture.installScript("hang-remote.sh", body: fixture.waitingBody)
    XCTAssertTrue(fixture.git(["config", "protocol.ext.allow", "always"]).isSuccess)
    XCTAssertTrue(fixture.git(["remote", "add", "origin", "ext::\(helper)"]).isSuccess)
    let files = managed()
    let outcome = WriteOutcome()

    _ = files.fetch(attended: false, onProgress: { _ in }, completion: outcome.receive)
    XCTAssertTrue(fixture.pumpUntilHung())
    fixture.expireIdleLimit(on: clock, until: { outcome.finished })
    XCTAssertTrue(outcome.finished, "止めずに返る")
    XCTAssertNotNil(outcome.failure)
    XCTAssertNotEqual(outcome.failure, .cancelled)
  }

  func testAHumanFetchIsNotTimedOut() throws {
    let helper = try fixture.installScript("hang-remote.sh", body: fixture.waitingBody)
    XCTAssertTrue(fixture.git(["config", "protocol.ext.allow", "always"]).isSuccess)
    XCTAssertTrue(fixture.git(["remote", "add", "origin", "ext::\(helper)"]).isSuccess)
    let files = managed()
    let outcome = WriteOutcome()
    let write = files.fetch(onProgress: { _ in }, completion: outcome.receive)
    assertStopped(write, outcome)
  }

  func testAServiceLivesUntilItsWritesReturn() throws {
    try fixture.installHook("pre-commit", body: fixture.waitingBody)
    try stageChange()
    var held: RootFiles? = RootFiles.shared(for: root)
    pumpMain(until: { held?.status != nil }, "status の初回取得")
    weak let observed = held
    let committed = WriteOutcome()
    let queued = WriteOutcome()
    held?.commit(message: "blocked", content: .staged("a.txt"), completion: committed.receive)
    XCTAssertTrue(fixture.pumpUntilHung())
    let write = held?.stage(
      [GitStatus.Row(path: "a.txt", originalPath: nil)], completion: queued.receive)
    held = nil

    XCTAssertNotNil(observed, "書き込み中は生きている")
    XCTAssertTrue(RootFiles.shared(for: root) === observed, "同じ根なら同じもの")
    write?.cancel()
    pumpMain(until: { queued.finished }, "止めた順番待ちが返る")
    fixture.release()
    pumpMain(until: { committed.finished }, timeout: 20, "握る者が離れても完了が返る")
    pumpMain(until: { observed == nil }, "返り終われば離れる")
  }

  func testStoppingAQueuedWriteReturnsAtOnceWithoutRunningGit() throws {
    try fixture.installHook("pre-commit", body: fixture.waitingBody)
    try stageChange()
    let files = managed()
    let first = WriteOutcome()
    files.commit(message: "blocked", content: .staged("a.txt"), completion: first.receive)
    XCTAssertTrue(fixture.pumpUntilHung())
    try "b\n".write(toFile: root + "/b.txt", atomically: true, encoding: .utf8)
    let queued = WriteOutcome()
    let write = files.stage(
      [GitStatus.Row(path: "b.txt", originalPath: nil)], completion: queued.receive)

    write.cancel()
    pumpMain(until: { queued.finished }, "前の書き込みを待たずに返る")
    XCTAssertEqual(queued.failure, .cancelled)
    XCTAssertFalse(first.finished, "前の書き込みはまだ止まっている（hook は待ちを解くまで返らない）")

    fixture.release()
    pumpMain(until: { first.finished }, timeout: 20)
    XCTAssertNil(first.failure)
    XCTAssertEqual(
      fixture.git(["status", "--porcelain", "--", "b.txt"]).stdoutText, "?? b.txt\n",
      "止めたステージは走らない")
  }
}
