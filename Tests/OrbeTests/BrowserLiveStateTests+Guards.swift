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
    let ephemeral = makeSocket(root: "/repo", port: 5174, identity: ephemeralId)
    XCTAssertTrue(engine.ingestScan([ephemeral], now: base).probesToRun.isEmpty)
    XCTAssertTrue(engine.ingestScan([], now: base + 0.4).probesToRun.isEmpty)
    XCTAssertTrue(engine.snapshot.running.isEmpty)

    let devId = BrowserLiveProcessIdentity(pid: 401, startSec: 2, startUsec: 0)
    let dev = makeSocket(root: "/repo", port: 5174, identity: devId)
    let tDev = base + 1.0
    _ = engine.ingestScan([dev], now: tDev)
    let probeStep = engine.ingestScan([dev], now: tDev + engine.config.appearDebounce)
    XCTAssertEqual(probeStep.probesToRun.count, 1)
    let promoted = engine.applyProbeOutcomes(
      [.init(key: dev.observedKey, identity: devId, result: .html(resolvedHost: nil))],
      now: tDev + engine.config.appearDebounce + 0.05)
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
    let nonHTMLSock = makeSocket(root: "/repo", port: 6000, identity: nonHTMLId)
    let tNonHTML = base + 5.0
    _ = engine.ingestScan([nonHTMLSock], now: tNonHTML)
    let firstProbe = engine.ingestScan([nonHTMLSock], now: tNonHTML + engine.config.appearDebounce)
    XCTAssertEqual(firstProbe.probesToRun.count, 1)
    _ = engine.applyProbeOutcomes(
      [.init(key: nonHTMLSock.observedKey, identity: nonHTMLId, result: .nonHTML)],
      now: tNonHTML + engine.config.appearDebounce + 0.05)
    let cachedSkip = engine.ingestScan([nonHTMLSock], now: base + 7.0)
    XCTAssertTrue(cachedSkip.probesToRun.isEmpty, "同一プロセス同一ポートの .nonHTML は再プローブしない")

    let reusedPID = BrowserLiveProcessIdentity(pid: 500, startSec: 11, startUsec: 0)
    let reusedSock = makeSocket(root: "/repo", port: 6000, identity: reusedPID)
    let tReused = base + 8.0
    _ = engine.ingestScan([reusedSock], now: tReused)
    let reprobe = engine.ingestScan([reusedSock], now: tReused + engine.config.appearDebounce)
    XCTAssertEqual(reprobe.probesToRun.count, 1, "同一 PID でも開始時刻が異なればキャッシュを引き継がない")
    let upgraded = engine.applyProbeOutcomes(
      [.init(key: reusedSock.observedKey, identity: reusedPID, result: .html(resolvedHost: nil))],
      now: tReused + engine.config.appearDebounce + 0.05)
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
    scanner.sockets = [makeSocket(root: "/repo", port: 5173, identity: id)]

    let monitor = SystemBrowserLiveMonitor(
      scanner: scanner, prober: prober, clock: timers.clock, scanQueue: scanQueue)
    var snapshots: [BrowserLiveObservedSnapshot] = []
    monitor.onSnapshot = { snapshots.append($0) }

    monitor.start()
    monitor.updateWatchedRoots(["/repo"])
    pumpMain(
      until: { scanner.scanCount == 1 && manual.scheduled.count == 1 },
      timeout: 5, "初回走査と単一タイマー予約")
    manual.advance(by: 0.8)
    pumpMain(
      until: { snapshots.count == 1 && manual.scheduled.count == 1 },
      timeout: 5, "出現デバウンス満了後の稼働スナップショット配信")

    // 背面可視（5.0s 周期）では 2.0s 経過しても発火せず、5.0s 到達で走査する。
    monitor.updateVisibility(.backgroundVisible)
    let countInBackground = scanner.scanCount
    XCTAssertEqual(manual.advance(by: 2.0), 0, "背面可視では 2.0s で発火しない")
    nextTurn()
    scanQueue.sync {}
    XCTAssertEqual(scanner.scanCount, countInBackground, "背面可視では 2.0s で走査しない")
    manual.advance(by: 3.0)
    pumpMain(
      until: { scanner.scanCount == countInBackground + 1 && manual.scheduled.count == 1 },
      timeout: 5, "背面可視 5.0s 到達での走査と単一タイマー維持")

    // 前面（2.0s 周期）へ戻すと 2.0s で走査する。
    monitor.updateVisibility(.foreground)
    let countInForeground = scanner.scanCount
    manual.advance(by: 2.0)
    pumpMain(
      until: { scanner.scanCount == countInForeground + 1 && manual.scheduled.count == 1 },
      timeout: 5, "前面復帰後 2.0s 到達での走査と単一タイマー維持")

    // 消失デバウンス開始後、満了時の空スキャン進行中に stop() → 遅延完了が届いても破棄される。
    scanner.sockets = []
    manual.advance(by: 2.0)
    pumpMain(
      until: { scanner.scanCount == countInForeground + 2 && manual.scheduled.count == 1 },
      timeout: 5, "空スキャンによる消失デバウンス開始と単一タイマー予約")
    let release = DispatchSemaphore(value: 0)
    defer {
      scanner.onScan = nil
      release.signal()
    }
    scanner.resetEntered()
    scanner.onScan = { release.wait() }
    let snapshotsBeforeStop = snapshots.count
    manual.advance(by: 1.0)
    pumpMain(until: { scanner.didEnterScan }, timeout: 5, "遅延確認用スキャンの開始")
    monitor.stop()
    scanner.onScan = nil
    release.signal()
    scanQueue.sync {}
    nextTurn()
    XCTAssertEqual(snapshots.count, snapshotsBeforeStop, "stop() 後の遅延走査結果は破棄する")
    XCTAssertTrue(manual.scheduled.isEmpty, "stop() 後の遅延完了でタイマーを再予約しない")
  }

  /// プローブ進行中に `stop()` → `start()` しても `.probing` がスタックせず再プローブされて昇格する。
  @MainActor
  func testMonitorReprobesAfterStopDuringInFlightProbe() {
    let manual = ManualClock()
    let timers = manual.makeTimers()
    let scanQueue = DispatchQueue(label: "test.browser.live.monitor.reprobe")
    let scanner = GateableStubScanner()
    let prober = GateableProber(result: .html(resolvedHost: nil))
    let id = BrowserLiveProcessIdentity(pid: 889, startSec: 1, startUsec: 0)
    scanner.sockets = [makeSocket(root: "/repo", port: 5173, identity: id)]

    let monitor = SystemBrowserLiveMonitor(
      scanner: scanner, prober: prober, clock: timers.clock, scanQueue: scanQueue)
    var snapshots: [BrowserLiveObservedSnapshot] = []
    monitor.onSnapshot = { snapshots.append($0) }

    monitor.start()
    monitor.updateWatchedRoots(["/repo"])
    pumpMain(
      until: { scanner.scanCount == 1 && manual.scheduled.count == 1 },
      timeout: 5, "初回走査完了")

    let releaseProbe = DispatchSemaphore(value: 0)
    var didRelease = false
    let unlockProbe: () -> Void = {
      prober.onProbe = nil
      if !didRelease {
        didRelease = true
        releaseProbe.signal()
      }
    }
    defer { unlockProbe() }
    prober.onProbe = { releaseProbe.wait() }

    manual.advance(by: 0.8)
    pumpMain(until: { prober.probeCount == 1 }, timeout: 5, "初回プローブ開始")

    monitor.stop()
    unlockProbe()
    scanQueue.sync {}
    nextTurn()
    XCTAssertTrue(snapshots.isEmpty, "stop() 前に開始した遅延プローブ結果は破棄される")

    monitor.start()
    pumpMain(
      until: { prober.probeCount == 2 && snapshots.last?.running.count == 1 },
      timeout: 5, "再開後に .probing がスタックせず再プローブされて稼働へ昇格")
    XCTAssertEqual(snapshots.last?.running.first?.identity, id)
    monitor.stop()
  }

  @MainActor
  func testStoreSuppressesAutoOpenWhenSecondWorkspaceAddsRunningRoot() throws {
    let store = BrowserLiveStore()
    let wsA = UUID()
    let wsB = UUID()
    let t0 = Date(timeIntervalSince1970: 8_000)
    let initialTargets = [
      BrowserLiveWorkspaceTarget(workspaceId: wsA, roots: ["/repo"]),
      BrowserLiveWorkspaceTarget(workspaceId: wsB, roots: ["/other"]),
    ]
    _ = store.project(snapshot: .empty, targets: initialTargets, now: t0, activeWorkspaceId: wsA)

    let existing = makeServer(root: "/repo", port: 5173, isBaseline: false, pid: 601)
    let startedOnA = store.project(
      snapshot: BrowserLiveObservedSnapshot(running: [existing]),
      targets: initialTargets, now: t0.addingTimeInterval(1), activeWorkspaceId: wsA)
    XCTAssertEqual(startedOnA.autoOpenCandidate?.port, 5173)

    // wsB へ同 worktreeRoot を追加しても既稼働サーバーは自動オープンせず一覧・稼働件数にのみ反映する。
    let sharedTargets = [
      BrowserLiveWorkspaceTarget(workspaceId: wsA, roots: ["/repo"]),
      BrowserLiveWorkspaceTarget(workspaceId: wsB, roots: ["/other", "/repo"]),
    ]
    let addedOnB = store.project(
      snapshot: BrowserLiveObservedSnapshot(running: [existing]),
      targets: sharedTargets, now: t0.addingTimeInterval(2), activeWorkspaceId: wsB)
    XCTAssertNil(addedOnB.autoOpenCandidate, "新規追加ルートの既稼働サーバーは自動オープンしない")
    XCTAssertEqual(store.runningCount(for: wsB), 1)
    XCTAssertEqual(store.entries(for: wsB).map(\.port), [5173])

    // 加入済みルートで後から起動した別ポートの新規サーバーは wsB で自動オープンする。
    let newer = makeServer(root: "/repo", port: 5174, isBaseline: false, pid: 602)
    let startedOnB = store.project(
      snapshot: BrowserLiveObservedSnapshot(running: [existing, newer]),
      targets: sharedTargets, now: t0.addingTimeInterval(3), activeWorkspaceId: wsB)
    XCTAssertEqual(startedOnB.autoOpenCandidate?.port, 5174)
  }

  @MainActor
  func testStoreSeparatesNonStandardLoopbackOnSameWorktreeAndPort() throws {
    let store = BrowserLiveStore()
    let ws = UUID()
    let t0 = Date(timeIntervalSince1970: 9_000)
    let targets = [BrowserLiveWorkspaceTarget(workspaceId: ws, roots: ["/repo"])]
    let sStd = makeServer(root: "/repo", host: "127.0.0.1", port: 8080, isBaseline: true, pid: 701)
    let sCustom = makeServer(
      root: "/repo", host: "127.0.0.2", port: 8080, isBaseline: true, pid: 702)
    _ = store.project(
      snapshot: BrowserLiveObservedSnapshot(running: [sStd, sCustom]),
      targets: targets, now: t0, activeWorkspaceId: ws)
    let entries = store.entries(for: ws)
    XCTAssertEqual(entries.count, 2)
    let eStd = try XCTUnwrap(entries.first { $0.endpointKey.baseHost == "localhost" })
    let eCustom = try XCTUnwrap(entries.first { $0.endpointKey.baseHost == "127.0.0.2" })
    XCTAssertNotEqual(eStd.id, eCustom.id)
    XCTAssertNotEqual(eStd.endpointKey, eCustom.endpointKey)

    _ = store.closeRunningEntry(eStd.id, in: ws)
    XCTAssertTrue(store.isManuallyClosed(eStd.endpointKey))
    XCTAssertFalse(store.isManuallyClosed(eCustom.endpointKey))
  }

  func testEngineRetainsResolvedHostOnBriefAbsenceAndFallsBackOnDrop() {
    let base = TimerClock.uptime.now()
    var engine = BrowserLiveEngine()
    let id = BrowserLiveProcessIdentity(pid: 901, startSec: 1, startUsec: 0)
    let otherId = BrowserLiveProcessIdentity(pid: 902, startSec: 2, startUsec: 0)
    let multiSock = makeSocket(
      root: "/repo", host: "localhost", port: 5175, identity: id,
      addresses: [.ipv6("::1"), .ipv4("127.0.0.1")])
    let tProbe = base + engine.config.appearDebounce
    _ = engine.ingestScan([multiSock], now: base)
    XCTAssertEqual(engine.ingestScan([multiSock], now: tProbe).probesToRun.count, 1)
    let promoted = engine.applyProbeOutcomes(
      [.init(key: multiSock.observedKey, identity: id, result: .html(resolvedHost: "127.0.0.1"))],
      now: tProbe + 0.05)
    XCTAssertEqual(promoted.snapshot.running.first?.displayHost, "127.0.0.1")

    // 瞬間欠落（.pendingDisappear）からの同一 PID 復帰で resolvedHost キャッシュを維持する。
    let tMiss = base + 2.0
    _ = engine.ingestScan([], now: tMiss)
    XCTAssertEqual(engine.cachedProbeCount, 1, "消失猶予中は稼働中 PID の probeCache を回収しない")
    let recovered = engine.ingestScan([multiSock], now: tMiss + 0.5)
    XCTAssertTrue(recovered.probesToRun.isEmpty)
    XCTAssertEqual(recovered.snapshot.running.first?.displayHost, "127.0.0.1")
    XCTAssertEqual(recovered.snapshot.running.first?.url.absoluteString, "http://127.0.0.1:5175/")

    // 一時的な別 PID 到来（.replacingPendingAppear）からの元 PID 復帰でも維持する。
    let otherSock = makeSocket(root: "/repo", host: "localhost", port: 5175, identity: otherId)
    let tTemp = base + 4.0
    _ = engine.ingestScan([otherSock], now: tTemp)
    let reverted = engine.ingestScan([multiSock], now: tTemp + 0.3)
    XCTAssertEqual(reverted.snapshot.running.first?.displayHost, "127.0.0.1")

    // probeAddresses から resolvedHost が外れたら socket.displayHost へフォールバックする。
    let v6Only = makeSocket(
      root: "/repo", host: "localhost", port: 5175, identity: id, addresses: [.ipv6("::1")])
    let fallenBack = engine.ingestScan([v6Only], now: base + 5.0)
    XCTAssertEqual(fallenBack.snapshot.running.first?.displayHost, "localhost")
    XCTAssertEqual(fallenBack.snapshot.running.first?.url.absoluteString, "http://localhost:5175/")

    // 消失猶予満了後は probeCache を回収する。
    let tGone = base + 6.0
    _ = engine.ingestScan([], now: tGone)
    _ = engine.ingestScan([], now: tGone + engine.config.disappearDebounce)
    XCTAssertEqual(engine.cachedProbeCount, 0)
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

private final class GateableProber: BrowserLiveHTTPProbing, @unchecked Sendable {
  private let lock = NSLock()
  private let result: BrowserLiveProbeResult
  private var count = 0
  private var hook: (@Sendable () -> Void)?

  init(result: BrowserLiveProbeResult) {
    self.result = result
  }

  var onProbe: (@Sendable () -> Void)? {
    get { lock.withLock { hook } }
    set { lock.withLock { hook = newValue } }
  }

  var probeCount: Int { lock.withLock { count } }

  func probe(
    addresses: [BrowserLiveProbeAddress], displayHost: String, port: UInt16
  ) -> BrowserLiveProbeResult {
    let currentHook: (@Sendable () -> Void)? = lock.withLock {
      count += 1
      return hook
    }
    currentHook?()
    return result
  }
}
