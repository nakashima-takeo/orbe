import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class ShellPATHTests: OrbeTestCase {
  private var stubDir: URL!

  override func setUpWithError() throws {
    stubDir = TestScratch.caseDir
      .appendingPathComponent("ShellPATHTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: stubDir, withIntermediateDirectories: true)
  }

  private func stubShell(_ body: String) throws -> String {
    let url = stubDir.appendingPathComponent("shell-\(UUID().uuidString)")
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url.path
  }

  func testComposeAppendsMissingKnownPaths() {
    XCTAssertEqual(
      ShellPATH.compose(login: "/usr/bin:/bin", known: ShellPATH.defaultKnownPaths),
      "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin:/usr/sbin:/sbin")
  }

  func testComposeDropsDuplicates() {
    XCTAssertEqual(
      ShellPATH.compose(login: "/usr/bin:/usr/bin:/bin", known: ShellPATH.defaultKnownPaths),
      "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin:/usr/sbin:/sbin", "重複は初出だけ残す")
  }

  func testSanitizeRejectsEmpty() {
    XCTAssertNil(ShellPATH.sanitize(nil))
    XCTAssertNil(ShellPATH.sanitize(""))
    XCTAssertNil(ShellPATH.sanitize("   \n "))
  }

  func testSanitizeDropsNonAbsoluteEntries() {
    XCTAssertEqual(ShellPATH.sanitize("relative/bin:/usr/bin"), "/usr/bin")
    XCTAssertNil(ShellPATH.sanitize("relative/bin:another"), "絶対パスが 1 つも残らなければ捨てる")
  }

  func testSanitizeRejectsMultilineValue() {
    XCTAssertNil(ShellPATH.sanitize("PATH=/usr/bin\nSHLVL=1"))
  }

  func testFailedProbeFallsBackToKnownPaths() {
    XCTAssertEqual(
      ShellPATH(probe: { nil }).value(), ShellPATH.knownPaths.joined(separator: ":"))
    XCTAssertEqual(
      ShellPATH(probe: { "garbage" }).value(), ShellPATH.knownPaths.joined(separator: ":"),
      "検査を通らない値は probe 失敗と同じ扱い")
  }

  func testProbeRunsOncePerProcess() {
    let counter = CallCounter()
    let sut = ShellPATH(probe: {
      counter.increment()
      return "/usr/bin:/bin"
    })
    for _ in 0..<5 { sut.start() }
    DispatchQueue.concurrentPerform(iterations: 20) { _ in _ = sut.value() }
    XCTAssertEqual(counter.count, 1)
  }

  func testDiskCacheAnswersWithoutWaitingForProbe() throws {
    AppStatePersistence.update { $0.cachedShellPath = "/opt/custom/bin:/usr/bin" }
    let clock = ManualClock()
    let blocked = DispatchSemaphore(value: 0)
    defer { blocked.signal() }
    let sut = ShellPATH(
      probe: {
        blocked.wait()
        return nil
      }, clock: clock.waits)
    sut.start()
    let answer = value(of: sut)
    XCTAssertTrue(sleepUntil(10) { answer.isDone || !clock.sleepingDeadlines.isEmpty }, "返るか眠る")
    XCTAssertEqual(clock.sleepingDeadlines, [], "同期待ちへ落ちていない（時刻を進めずに返る）")
    XCTAssertTrue(answer.value?.hasPrefix("/opt/custom/bin:/usr/bin:") == true, "キャッシュ値が先頭に載る")
  }

  func testProbeResultIsPersistedWithoutKnownPaths() {
    let sut = ShellPATH(probe: { "/opt/custom/bin:/usr/bin" })
    sut.start()
    XCTAssertTrue(
      waitForCachedShellPath { $0 == "/opt/custom/bin:/usr/bin" }, "既知パスは焼き込まれない")
  }

  func testFailedProbeKeepsDiskCache() {
    AppStatePersistence.update { $0.cachedShellPath = "/opt/custom/bin:/usr/bin" }
    let sut = ShellPATH(probe: { nil })
    sut.start()
    _ = sut.value()
    XCTAssertTrue(
      holds(for: 0.1) { AppStatePersistence.load()?.cachedShellPath == "/opt/custom/bin:/usr/bin" },
      "失敗した probe は保存を書き換えない")
  }

  func testDelayedProbeFromPreviousStateFileDoesNotOverwriteCurrentStateFile() {
    let previousURL = TestScratch.caseDir.appendingPathComponent("previous-app-state.json")
    let currentURL = AppStatePersistence.fileURL
    let clock = ManualClock()
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    defer {
      release.signal()
      AppStatePersistence.fileURLOverride = currentURL
    }

    AppStatePersistence.fileURLOverride = previousURL
    let stale = ShellPATH(
      probe: {
        entered.signal()
        release.wait()
        return "/opt/stale/bin:/usr/bin"
      }, clock: clock.waits)
    stale.start()
    XCTAssertEqual(entered.wait(timeout: .now() + 5), .success, "前提: 旧ケースの probe が走っている")

    AppStatePersistence.fileURLOverride = currentURL
    AppStatePersistence.update { $0.cachedShellPath = "/opt/current/bin:/usr/bin" }

    let settled = value(of: stale, wait: .settled)
    XCTAssertTrue(
      awaitSleeper(clock, clock.now + ShellPATH.probeTimeout),
      "切り替わり前の ShellPATH は現在の app-state.json のキャッシュを読まずに probe 完了を待つ")
    XCTAssertFalse(settled.isDone)

    release.signal()
    pumpMain(until: { settled.isDone }, "前提: 旧インスタンスの probe 自体は完了している")
    XCTAssertEqual(
      settled.value,
      ShellPATH.compose(login: "/opt/stale/bin:/usr/bin"),
      "前提: 旧インスタンスの probe 自体は完了している")
    XCTAssertTrue(
      holds(for: 0.1) {
        AppStatePersistence.load()?.cachedShellPath == "/opt/current/bin:/usr/bin"
      },
      "切り替わり前の ShellPATH の遅延保存は現在の app-state.json を上書きしない")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: previousURL.path),
      "切り替わり後は旧 app-state.json にも書き込まない")
  }

  func testSyncWaitBudgetIsSharedAcrossCalls() {
    let clock = ManualClock()
    let blocked = DispatchSemaphore(value: 0)
    defer { blocked.signal() }
    let sut = ShellPATH(
      probe: {
        blocked.wait()
        return nil
      }, clock: clock.waits)
    sut.start()
    let floor = ShellPATH.knownPaths.joined(separator: ":")

    let first = value(of: sut)
    XCTAssertTrue(awaitSleeper(clock, clock.now + ShellPATH.syncWaitBudget), "最初の呼びは天井まで待つ")
    XCTAssertEqual(
      clock.advance(by: ShellPATH.syncWaitBudget + 1), 1,
      "天井まで進めると、待ち手を、進めた呼び出しの中で起こす。進めた呼び出しが戻った時点でこれが成り立たなくなったら、"
        + "testSettledWaitReturnsProbeResult が、天井では返らないことを確かめる時点（進めた直後）も成り立たない")
    pumpMain(until: { first.value != nil }, "天井で返る")
    XCTAssertEqual(first.value, floor)

    for _ in 0..<2 {
      let next = value(of: sut)
      pumpMain(until: { next.value != nil || !clock.sleepingDeadlines.isEmpty }, "返るか眠る")
      XCTAssertEqual(next.value, floor, "予算は呼び出しごとに配り直さない（眠らずに返る）")
      XCTAssertEqual(clock.sleepingDeadlines, [])
    }
  }

  func testSettledWaitReturnsProbeResult() {
    let clock = ManualClock()
    let released = DispatchSemaphore(value: 0)
    let sut = ShellPATH(
      probe: {
        released.wait()
        return "/opt/custom/bin:/usr/bin"
      }, clock: clock.waits)
    sut.start()

    let settled = value(of: sut, wait: .settled)
    XCTAssertTrue(awaitSleeper(clock, clock.now + ShellPATH.probeTimeout), "probe の上限で眠る")
    XCTAssertEqual(
      clock.advance(by: ShellPATH.syncWaitBudget + 1), 0, "同期待ちの天井を越えても起こさない")
    released.signal()
    pumpMain(until: { settled.value != nil }, "probe の着地で返る")
    XCTAssertTrue(
      settled.value?.hasPrefix("/opt/custom/bin:/usr/bin:") == true,
      "同期待ちの天井を越えても probe の着地を待つ")
  }

  func testUnchangedValueIsNotRewritten() throws {
    AppStatePersistence.update { $0.cachedShellPath = "/opt/custom/bin:/usr/bin" }
    let url = try appStateFile()
    let before = try modificationDate(of: url)
    let sut = ShellPATH(probe: { "/opt/custom/bin:/usr/bin" })
    sut.start()
    _ = sut.value()
    XCTAssertTrue(
      holds(for: 0.1) { (try? modificationDate(of: url)) == before }, "値が変わらないなら書き直さない")
  }

  func testProbeTakesLastPathLine() throws {
    let shell = try stubShell("echo PATH=/noise\necho PATH=/usr/bin:/bin")
    XCTAssertEqual(ShellPATH.probeLoginShell(shell: shell), "/usr/bin:/bin")
  }

  func testProbeReturnsNilWhenNoPathLine() throws {
    let shell = try stubShell("echo SHLVL=1")
    XCTAssertNil(ShellPATH.probeLoginShell(shell: shell))
  }

  func testProbeAcceptsNonZeroExit() throws {
    let shell = try stubShell("echo PATH=/usr/bin:/bin\nexit 1")
    XCTAssertEqual(ShellPATH.probeLoginShell(shell: shell), "/usr/bin:/bin")
  }

  func testProbeStartsShellAsLoginInteractive() throws {
    let argsFile = stubDir.appendingPathComponent("args")
    let shell = try stubShell(
      "printf '%s\\n' \"$@\" > \"\(argsFile.path)\"\necho PATH=/usr/bin:/bin")
    XCTAssertEqual(ShellPATH.probeLoginShell(shell: shell), "/usr/bin:/bin")
    XCTAssertEqual(
      try String(contentsOf: argsFile, encoding: .utf8), "-l\n-i\n-c\n/usr/bin/env\n")
  }

  func testProbeSucceedsWhenGrandchildHoldsStdout() throws {
    let clock = ManualClock()
    let grandchild = stubDir.appendingPathComponent("grandchild").path
    let shell = try stubShell(
      """
      end=$(( $(date +%s) + 60 ))
      (while [ -d "\(stubDir.path)" ] && [ "$(date +%s)" -lt "$end" ]; do sleep 0.05; done) &
      echo $! > "\(grandchild).tmp" && mv "\(grandchild).tmp" "\(grandchild)"
      echo PATH=/usr/bin:/bin
      head -c 262144 /dev/zero | tr '\\0' x
      echo
      """)
    let probed = Probed()
    DispatchQueue.global().async {
      probed.set(ShellPATH.probeLoginShell(shell: shell, clock: clock.waits))
    }
    let deadline = clock.now + ShellPATH.probeTimeout
    let drain = try XCTUnwrap(
      clock.awaitSleeper(where: { $0.deadline.map { $0 < deadline } ?? false })?.deadline,
      "シェルの終了の後、上限より手前の期限（汲み出しの猶予）で眠る")
    clock.advance(to: drain)
    pumpMain(until: { probed.isDone }, "EOF を待ち続けない")
    XCTAssertEqual(probed.value, "/usr/bin:/bin")
    let pid = try XCTUnwrap(
      pid_t(
        try String(contentsOfFile: grandchild, encoding: .utf8).trimmingCharacters(
          in: .whitespacesAndNewlines)))
    XCTAssertEqual(kill(pid, 0), 0, "前提: 孫が stdout を握っていて EOF は来ていない（猶予で返った）")
  }

  func testProbeGivesUpAtTimeout() throws {
    let clock = ManualClock()
    let began = stubDir.appendingPathComponent("began").path
    let shell = try stubShell(": > \"\(began)\"\nsleep 30")
    let probed = Probed()
    DispatchQueue.global().async {
      probed.set(ShellPATH.probeLoginShell(shell: shell, clock: clock.waits))
    }
    pumpMain(until: { FileManager.default.fileExists(atPath: began) }, "前提: シェルが固まっている")
    let deadline = clock.now + ShellPATH.probeTimeout
    XCTAssertNotNil(clock.awaitSleeper(until: deadline), "上限の期限で眠る")
    clock.advance(to: deadline)
    pumpMain(until: { probed.isDone }, "上限で戻る")
    XCTAssertNil(probed.value)
  }

  private func waitForCachedShellPath(_ matches: (String?) -> Bool) -> Bool {
    waitUntil(2) { matches(AppStatePersistence.load()?.cachedShellPath) }
  }

  private func awaitSleeper(_ clock: ManualClock, _ deadline: WaitClock.Instant) -> Bool {
    sleepUntil(10) { clock.sleepingDeadlines.contains(deadline) }
  }

  private func value(of sut: ShellPATH, wait: ShellPATH.Wait = .bounded) -> Probed {
    let probed = Probed()
    DispatchQueue.global().async { probed.set(sut.value(wait: wait)) }
    return probed
  }

  private func modificationDate(of url: URL) throws -> Date? {
    try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
  }
}

private final class Probed: @unchecked Sendable {
  private let lock = NSLock()
  private var done = false
  private var stored: String?
  func set(_ value: String?) {
    lock.withLock {
      done = true
      stored = value
    }
  }
  var isDone: Bool { lock.withLock { done } }
  var value: String? { lock.withLock { stored } }
}

private final class CallCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  func increment() { lock.withLock { value += 1 } }
  var count: Int { lock.withLock { value } }
}
