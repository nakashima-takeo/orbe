import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `BrowserLiveEngine` の一時ポート不発・瞬間再バインド復帰・PID 再利用区別、
/// および `SystemBrowserLiveMonitor` の可視性ポーリング周期切替と `stop()` 後遅延結果破棄を守る。
extension BrowserLiveStateTests {
  func testEngineIgnoresEphemeralPortRecoversFromBriefDisappearAndDistinguishesReusedPID() {
    let base = TimerClock.uptime.now()
    var engine = BrowserLiveEngine()

    // 1. 初回スキャンで現れた一時ポートが 0.8s 未満で閉じるとプローブせず、baseline 属性も残留しない。
    let ephemeralId = BrowserLiveProcessIdentity(pid: 400, startSec: 1, startUsec: 0)
    let ephemeral = socket(root: "/repo", port: 5174, identity: ephemeralId)
    XCTAssertTrue(engine.ingestScan([ephemeral], now: base).probesToRun.isEmpty)
    XCTAssertTrue(engine.ingestScan([], now: base + 0.4).probesToRun.isEmpty)
    XCTAssertTrue(engine.snapshot.running.isEmpty)

    let devId = BrowserLiveProcessIdentity(pid: 401, startSec: 2, startUsec: 0)
    let dev = socket(root: "/repo", port: 5174, identity: devId)
    _ = engine.ingestScan([dev], now: base + 1.0)
    let probeStep = engine.ingestScan([dev], now: base + 1.8)
    XCTAssertEqual(probeStep.probesToRun.count, 1)
    let promoted = engine.applyProbeOutcomes(
      [.init(key: dev.observedKey, identity: devId, result: .html(resolvedHost: nil))],
      now: base + 1.85)
    XCTAssertEqual(promoted.snapshot.running.first?.isBaseline, false)

    // 2. 消失デバウンス（1.0s）未満で同一プロセスが復帰すると再プローブせず稼働状態を維持する。
    _ = engine.ingestScan([], now: base + 3.0)
    let rebound = engine.ingestScan([dev], now: base + 3.5)
    XCTAssertTrue(rebound.probesToRun.isEmpty, "瞬間再バインドで再プローブしない")
    XCTAssertEqual(rebound.snapshot.running.count, 1)
    let afterWindow = engine.ingestScan([dev], now: base + 4.5)
    XCTAssertEqual(afterWindow.snapshot.running.count, 1, "復帰後は消失デバウンスを解除し稼働維持")

    // 3. 同一 (pid, startSec, startUsec, port) は .nonHTML キャッシュが効き、PID 再利用（開始時刻変化）は再プローブする。
    let nonHTMLId = BrowserLiveProcessIdentity(pid: 500, startSec: 10, startUsec: 0)
    let nonHTMLSock = socket(root: "/repo", port: 6000, identity: nonHTMLId)
    _ = engine.ingestScan([nonHTMLSock], now: base + 5.0)
    let firstProbe = engine.ingestScan([nonHTMLSock], now: base + 5.8)
    XCTAssertEqual(firstProbe.probesToRun.count, 1)
    _ = engine.applyProbeOutcomes(
      [.init(key: nonHTMLSock.observedKey, identity: nonHTMLId, result: .nonHTML)], now: base + 5.85
    )
    let cachedSkip = engine.ingestScan([nonHTMLSock], now: base + 7.0)
    XCTAssertTrue(cachedSkip.probesToRun.isEmpty, "同一プロセス同一ポートの .nonHTML は再プローブしない")

    let reusedPID = BrowserLiveProcessIdentity(pid: 500, startSec: 11, startUsec: 0)
    let reusedSock = socket(root: "/repo", port: 6000, identity: reusedPID)
    _ = engine.ingestScan([reusedSock], now: base + 8.0)
    let reprobe = engine.ingestScan([reusedSock], now: base + 8.8)
    XCTAssertEqual(reprobe.probesToRun.count, 1, "同一 PID でも開始時刻が異なればキャッシュを引き継がない")
    let upgraded = engine.applyProbeOutcomes(
      [.init(key: reusedSock.observedKey, identity: reusedPID, result: .html(resolvedHost: nil))],
      now: base + 8.85)
    XCTAssertEqual(upgraded.snapshot.running.first?.identity, reusedPID)
  }

  @MainActor
  func testMonitorUpdatesPollingIntervalForVisibilityAndDropsLateScanAfterStop() {
    let manual = ManualClock()
    let timers = manual.makeTimers()
    let scanQueue = DispatchQueue(label: "test.browser.live.monitor.guards")
    let scanner = GateableStubScanner()
    let prober = FixedResultProber(result: .html(resolvedHost: nil))
    let id = BrowserLiveProcessIdentity(pid: 888, startSec: 1, startUsec: 0)
    scanner.sockets = [socket(root: "/repo", port: 5173, identity: id)]

    let monitor = SystemBrowserLiveMonitor(
      scanner: scanner, prober: prober, clock: timers.clock, scanQueue: scanQueue)
    var snapshots: [BrowserLiveObservedSnapshot] = []
    monitor.onSnapshot = { snapshots.append($0) }

    monitor.start()
    monitor.updateWatchedRoots(["/repo"])
    waitUntil(5) { scanner.scanCount == 1 && manual.scheduled.count == 1 }
    manual.advance(by: 0.8)
    waitUntil(5) { snapshots.count == 1 && manual.scheduled.count == 1 }

    // 背面可視（5.0s 周期）では 2.0s 経過しても発火せず、5.0s 到達で走査する。
    monitor.updateVisibility(.backgroundVisible)
    let countInBackground = scanner.scanCount
    manual.advance(by: 2.0)
    scanQueue.sync {}
    nextTurn()
    XCTAssertEqual(scanner.scanCount, countInBackground, "背面可視では 2.0s で走査しない")
    manual.advance(by: 3.0)
    waitUntil(5) { scanner.scanCount == countInBackground + 1 && manual.scheduled.count == 1 }

    // 前面（2.0s 周期）へ戻すと 2.0s で走査する。
    monitor.updateVisibility(.foreground)
    let countInForeground = scanner.scanCount
    manual.advance(by: 2.0)
    waitUntil(5) { scanner.scanCount == countInForeground + 1 && manual.scheduled.count == 1 }

    // 消失デバウンス開始後、満了時の空スキャン進行中に stop() → 遅延完了が届いても破棄される。
    scanner.sockets = []
    manual.advance(by: 2.0)
    waitUntil(5) { scanner.scanCount == countInForeground + 2 && manual.scheduled.count == 1 }
    let release = DispatchSemaphore(value: 0)
    scanner.resetEntered()
    scanner.onScan = {
      release.wait()
    }
    let snapshotsBeforeStop = snapshots.count
    manual.advance(by: 1.0)
    waitUntil(5) { scanner.didEnterScan }
    monitor.stop()
    scanner.onScan = nil
    release.signal()
    scanQueue.sync {}
    nextTurn()
    XCTAssertEqual(snapshots.count, snapshotsBeforeStop, "stop() 後の遅延走査結果は破棄する")
    XCTAssertTrue(manual.scheduled.isEmpty, "stop() 後の遅延完了でタイマーを再予約しない")
  }

  private func socket(
    root: String, port: UInt16, identity: BrowserLiveProcessIdentity
  ) -> BrowserLiveListeningSocket {
    BrowserLiveListeningSocket(
      worktreeRoot: root, displayHost: "localhost", port: port,
      identity: identity, probeAddresses: [.ipv4("127.0.0.1")])
  }
}

private final class GateableStubScanner: BrowserLiveProcessScanning, @unchecked Sendable {
  private let lock = NSLock()
  private var storedSockets: [BrowserLiveListeningSocket] = []
  private var count = 0
  private var entered = false
  private var hook: (@Sendable () -> Void)?

  var sockets: [BrowserLiveListeningSocket] {
    get { lock.withLock { storedSockets } }
    set { lock.withLock { storedSockets = newValue } }
  }

  var onScan: (@Sendable () -> Void)? {
    get { lock.withLock { hook } }
    set { lock.withLock { hook = newValue } }
  }

  var scanCount: Int { lock.withLock { count } }
  var didEnterScan: Bool { lock.withLock { entered } }

  func resetEntered() {
    lock.withLock { entered = false }
  }

  func scan(
    watchedRoots: Set<String>,
    preferredPIDsByKey: [BrowserLiveObservedKey: pid_t]
  ) -> [BrowserLiveListeningSocket] {
    let currentHook: (@Sendable () -> Void)? = lock.withLock {
      entered = true
      return hook
    }
    currentHook?()
    return lock.withLock {
      count += 1
      return storedSockets.filter { watchedRoots.contains($0.worktreeRoot) }
    }
  }
}

private struct FixedResultProber: BrowserLiveHTTPProbing {
  let result: BrowserLiveProbeResult
  func probe(
    addresses: [BrowserLiveProbeAddress], displayHost: String, port: UInt16
  ) -> BrowserLiveProbeResult {
    result
  }
}
