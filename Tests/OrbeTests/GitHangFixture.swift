import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitHangFixture {
  let dir: URL
  private var ticks = 0

  init() throws {
    dir = TestScratch.caseDir.appendingPathComponent("orbe-githang-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try TempGitRepo.place(at: dir.appendingPathComponent("repo"))
  }

  var root: String { dir.appendingPathComponent("repo").path }
  var sentinel: String { dir.appendingPathComponent("sentinel").path }
  var started: String { dir.appendingPathComponent("started").path }
  var grandchild: String { dir.appendingPathComponent("grandchild").path }
  var worktreePath: String { dir.appendingPathComponent("wt").path }

  var waitingBody: String {
    waitingBody(marking: started)
  }

  func waitingBody(marking markerPath: String) -> String {
    """
    : > "\(markerPath)"
    end=$(( $(date +%s) + 60 ))
    while [ ! -f "\(sentinel)" ] && [ -d "\(dir.path)" ] && [ "$(date +%s)" -lt "$end" ]; do
      sleep 0.05
    done
    """
  }

  var pipeHoldingBody: String {
    """
    \(detachedGrandchild)
    \(waitingBody)
    """
  }

  var daemonizingBody: String {
    """
    \(detachedGrandchild)
    \(waitingBody)
    exit 0
    """
  }

  private var detachedGrandchild: String {
    """
    /usr/bin/perl -e '
      use POSIX; POSIX::setsid();
      my ($dir, $marker) = @ARGV;
      open(my $f, ">", "$marker.tmp") or die; print $f "$$\\n"; close($f);
      rename("$marker.tmp", $marker);
      my $end = time + 60;
      select(undef, undef, undef, 0.05) while -d $dir && time < $end;' "\(dir.path)" "\(grandchild)" &
    end=$(( $(date +%s) + 60 ))
    while [ ! -f "\(grandchild)" ] && [ -d "\(dir.path)" ] && [ "$(date +%s)" -lt "$end" ]; do
      sleep 0.01
    done
    """
  }

  var streamingBody: String {
    """
    : > "\(started)"
    n=1
    end=$(( $(date +%s) + 60 ))
    while [ ! -f "\(sentinel)" ] && [ -d "\(dir.path)" ] && [ "$(date +%s)" -lt "$end" ]; do
      if [ -f "\(dir.path)/tick-$n" ]; then
        echo tick
        n=$((n + 1))
      fi
      sleep 0.05
    done
    """
  }

  func installHook(_ name: String, body: String) throws {
    let hooks = (root as NSString).appendingPathComponent(".git/hooks")
    try FileManager.default.createDirectory(atPath: hooks, withIntermediateDirectories: true)
    try write(body: body, to: (hooks as NSString).appendingPathComponent(name))
  }

  @discardableResult
  func installScript(_ name: String, body: String) throws -> String {
    let path = dir.appendingPathComponent(name).path
    try write(body: body, to: path)
    return path
  }

  private func write(body: String, to path: String) throws {
    let script = """
      #!/bin/sh
      [ -n "$ORBE_GITHANG_PRIME" ] && exit 0
      \(body)
      """
    try script.write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    try prime(path)
  }

  private func prime(_ path: String) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.environment = ["ORBE_GITHANG_PRIME": "1"]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failure.setup("prime \(path)") }
  }

  func waitUntilHung(timeout: TimeInterval = 30) -> Bool {
    sleepUntil(timeout) { FileManager.default.fileExists(atPath: started) }
  }

  @MainActor
  func pumpUntilHung(timeout: TimeInterval = 30) -> Bool {
    waitUntil(timeout) { FileManager.default.fileExists(atPath: started) }
  }

  func release() {
    FileManager.default.createFile(atPath: sentinel, contents: Data())
  }

  func tick() {
    ticks += 1
    FileManager.default.createFile(
      atPath: dir.appendingPathComponent("tick-\(ticks)").path, contents: Data())
  }

  func grandchildIsAlive() -> Bool {
    guard let text = try? String(contentsOfFile: grandchild, encoding: .utf8),
      let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    else { return false }
    return kill(pid, 0) == 0
  }

  func expireIdleLimit(
    on clock: ManualClock, until settled: () -> Bool, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    expireIdleLimit(on: clock, advanceGrace: false, until: settled, file: file, line: line)
  }

  func expireIdleLimitAndGrace(
    on clock: ManualClock, until settled: () -> Bool, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    expireIdleLimit(on: clock, advanceGrace: true, until: settled, file: file, line: line)
  }

  private func expireIdleLimit(
    on clock: ManualClock, advanceGrace: Bool, until settled: () -> Bool,
    file: StaticString, line: UInt
  ) {
    var hasAdvanced = false
    var graceAdvanced = false
    let isSettled = waitUntil(30) {
      if hasAdvanced {
        if settled() { return true }
        if advanceGrace, !graceAdvanced,
          clock.advance(ifNextDeadlineIsAfter: GitRunner.terminationGrace) != nil
        {
          graceAdvanced = true
        }
        return false
      }
      guard let woken = clock.advance(ifNextDeadlineIsAfter: GitRunner.idleTimeout) else {
        return false
      }
      hasAdvanced = true
      XCTAssertGreaterThanOrEqual(
        woken, 1,
        "無出力の上限の期限まで進めると、眠っている待ち手を、進めた呼び出しの中で起こす。"
          + "進めた呼び出しが戻った時点で、まだ起こし終えていない形になったら、次のテストも、切らないことを確かめられなくなる: "
          + "RootFilesWriteStopTests の、見ている手の書き込みにある「期限なしで眠った待ち手が、時刻を進めた後も眠ったまま」"
          + "という確認と、"
          + "GitRunnerTimeoutTests.testStreamingCommandIsNotStopped にある「最後の出力から数え直した期限で眠り直す」という確認",
        file: file, line: line)
      return false
    }
    XCTAssertTrue(
      isSettled,
      hasAdvanced ? "上限まで進めた後、終わりが来ない" : "止まった git の待ち手が、無出力の上限の期限で眠らない",
      file: file, line: line)
  }

  func expireIdleLimitAwaitingGrace(
    on clock: ManualClock, file: StaticString = #filePath, line: UInt = #line
  ) -> WaitClock.Instant? {
    var grace: WaitClock.Instant?
    expireIdleLimit(
      on: clock,
      until: {
        grace = clock.asleep.compactMap(\.deadline).first {
          $0 - clock.now < GitRunner.terminationGrace + 0.001
        }
        return grace != nil
      }, file: file, line: line)
    return grace
  }

  @discardableResult
  func git(_ args: [String]) -> GitRunner.Output {
    GitRunner.shared.runSync(args, cwd: root)
  }

  enum Failure: Error { case setup(String) }
}
