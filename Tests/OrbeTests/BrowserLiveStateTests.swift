import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `BrowserLiveEngine`・`BrowserLiveStore`・`SystemBrowserLiveMonitor` の状態遷移・投影・隔離検証。
final class BrowserLiveStateTests: OrbeTestCase {

  func testEngineIsBaselineDoesNotLeakAfterNonHTMLAndEnforcesDebounce() {
    let base = TimerClock.uptime.now()
    var engine = BrowserLiveEngine()
    let id1 = BrowserLiveProcessIdentity(pid: 100, startSec: 10, startUsec: 0)
    let id2 = BrowserLiveProcessIdentity(pid: 200, startSec: 20, startUsec: 0)
    let sock1 = makeSocket(root: "/repo", port: 5173, identity: id1)

    let scan1 = engine.ingestScan([sock1], now: base)
    XCTAssertTrue(scan1.probesToRun.isEmpty, "出現デバウンス 0.8s 未満はプローブしない")
    XCTAssertEqual(engine.nextDeadline(now: base, visibility: .foreground), base + 0.8)

    let scan2 = engine.ingestScan([sock1], now: base + 0.8)
    XCTAssertEqual(scan2.probesToRun.count, 1)
    let nonHTML = engine.applyProbeOutcomes(
      [.init(key: sock1.observedKey, identity: id1, result: .nonHTML)], now: base + 0.85)
    XCTAssertTrue(nonHTML.snapshot.running.isEmpty)

    // 起動時に非 HTML だったポートが別 PID の HTML サーバーとして再起動したときは isBaseline == false。
    let sock2 = makeSocket(root: "/repo", port: 5173, identity: id2)
    _ = engine.ingestScan([sock2], now: base + 2.0)
    XCTAssertEqual(engine.cachedProbeCount, 0, "旧 PID の probeCache は自動 GC される")
    let scan4 = engine.ingestScan([sock2], now: base + 2.8)
    XCTAssertEqual(scan4.probesToRun.count, 1)
    let promoted = engine.applyProbeOutcomes(
      [.init(key: sock2.observedKey, identity: id2, result: .html(resolvedHost: nil))],
      now: base + 2.85)
    XCTAssertEqual(promoted.snapshot.running.count, 1)
    XCTAssertEqual(promoted.snapshot.running.first?.isBaseline, false)

    // 消失デバウンス 1.0s 未満は稼働維持、満了で除去。
    let missing1 = engine.ingestScan([], now: base + 4.0)
    XCTAssertEqual(missing1.snapshot.running.count, 1)
    XCTAssertEqual(engine.nextDeadline(now: base + 4.0, visibility: .foreground), base + 5.0)
    let missing2 = engine.ingestScan([], now: base + 5.0)
    XCTAssertTrue(missing2.snapshot.running.isEmpty)
  }

  func testEngineRetryableBackoffAndPerScanProbeLimit() {
    let base = TimerClock.uptime.now()
    var engine = BrowserLiveEngine()
    let id = BrowserLiveProcessIdentity(pid: 300, startSec: 1, startUsec: 0)
    let sock = makeSocket(root: "/repo", port: 3000, identity: id)

    _ = engine.ingestScan([sock], now: base)
    var t = base + 0.8
    for delay in [2.0, 4.0, 8.0] {
      let step = engine.ingestScan([sock], now: t)
      XCTAssertEqual(step.probesToRun.count, 1)
      _ = engine.applyProbeOutcomes(
        [.init(key: sock.observedKey, identity: id, result: .retryable)], now: t)
      let tooEarly = engine.ingestScan([sock], now: t + (delay - 0.1))
      XCTAssertTrue(tooEarly.probesToRun.isEmpty)
      let nextTime = t + delay
      t = nextTime
    }
    let finalAttempt = engine.ingestScan([sock], now: t)
    XCTAssertEqual(finalAttempt.probesToRun.count, 1)
    _ = engine.applyProbeOutcomes(
      [.init(key: sock.observedKey, identity: id, result: .retryable)], now: t)
    let settled = engine.ingestScan([sock], now: t + 100)
    XCTAssertTrue(settled.probesToRun.isEmpty, "3 回再試行後は .nonHTML 確定")

    var burstEngine = BrowserLiveEngine()
    let sockets = (0..<10).map { i in
      makeSocket(
        root: "/repo", port: UInt16(4000 + i),
        identity: BrowserLiveProcessIdentity(pid: pid_t(500 + i), startSec: 1, startUsec: 0))
    }
    _ = burstEngine.ingestScan(sockets, now: base)
    let burst = burstEngine.ingestScan(sockets, now: base + 0.8)
    XCTAssertEqual(burst.probesToRun.count, 8, "1 スキャン未キャッシュプローブ最大 8 件")
  }

  @MainActor
  func testStoreIsolatesWorkspaceIDsPrioritizesRunningAndSeparatesCloseVsRemove() throws {
    let store = BrowserLiveStore()
    let ws1 = UUID()
    let ws2 = UUID()
    let now = Date(timeIntervalSince1970: 1_000)
    let targets = [
      BrowserLiveWorkspaceTarget(workspaceId: ws1, roots: ["/repo"]),
      BrowserLiveWorkspaceTarget(workspaceId: ws2, roots: ["/repo"]),
    ]

    _ = store.project(snapshot: .empty, targets: targets, now: now, activeWorkspaceId: ws1)
    let s1 = makeServer(root: "/repo", port: 5173, isBaseline: false)
    let first = store.project(
      snapshot: BrowserLiveObservedSnapshot(running: [s1]),
      targets: targets, now: now, activeWorkspaceId: ws1)
    let e1 = try XCTUnwrap(store.entries(for: ws1).first)
    let e2 = try XCTUnwrap(store.entries(for: ws2).first)
    XCTAssertNotEqual(e1.id, e2.id, "別 workspace は同一 worktree でも固有 UUID を持つ")
    XCTAssertEqual(first.autoOpenCandidate?.id, e1.id)

    // 停止 → 削除しても manuallyClosedKeys へは登録されない。
    _ = store.project(
      snapshot: .empty, targets: targets, now: now.addingTimeInterval(10), activeWorkspaceId: ws1)
    XCTAssertEqual(store.entries(for: ws1).first?.isRunning, false)
    XCTAssertNotNil(store.removeStoppedEntry(e1.id, in: ws1))
    XCTAssertFalse(store.isManuallyClosed(e1.endpointKey))

    // 再起動時は同じ workspace 固有 UUID を再利用し、再度 autoOpen 候補になる。
    let restarted = store.project(
      snapshot: BrowserLiveObservedSnapshot(running: [s1]),
      targets: targets, now: now.addingTimeInterval(20), activeWorkspaceId: ws1)
    XCTAssertEqual(restarted.autoOpenCandidate?.id, e1.id)

    // 稼働中の閉鎖は manuallyClosedKeys へ登録し、一覧には残す。
    _ = store.selectLive(e1.id, in: ws1)
    _ = store.closeRunningEntry(e1.id, in: ws1)
    XCTAssertNil(store.activeLiveId(for: ws1))
    XCTAssertEqual(store.entries(for: ws1).count, 1)
    XCTAssertTrue(store.isManuallyClosed(e1.endpointKey))

    // 監視ルートから外れた（cd / タブ閉鎖）ら停止遷移せず即除去され removedEntryIds に含まれる。
    let detached = store.project(
      snapshot: BrowserLiveObservedSnapshot(running: [s1]),
      targets: [BrowserLiveWorkspaceTarget(workspaceId: ws1, roots: ["/other"])],
      now: now.addingTimeInterval(30), activeWorkspaceId: ws1)
    XCTAssertEqual(Set(detached.removedEntryIds), [e1.id, e2.id])
  }

  @MainActor
  func testStoreCapsRunningAndProtectsActiveAndRetainedStoppedEntries() {
    let store = BrowserLiveStore()
    let ws = UUID()
    let target = [BrowserLiveWorkspaceTarget(workspaceId: ws, roots: ["/repo"])]
    let t0 = Date(timeIntervalSince1970: 2_000)

    let initial = (0..<6).map {
      makeServer(root: "/repo", port: UInt16(3000 + $0), isBaseline: true)
    }
    _ = store.project(
      snapshot: BrowserLiveObservedSnapshot(running: initial),
      targets: target, now: t0, activeWorkspaceId: ws)
    let activeEntry = store.entries(for: ws)[0]  // 3000（最古停止）
    let retainedEntry = store.entries(for: ws)[1]  // 3001（2 番目に古い停止）
    _ = store.selectLive(activeEntry.id, in: ws)

    for i in 0..<6 {
      let remaining = initial.dropFirst(i + 1)
      _ = store.project(
        snapshot: BrowserLiveObservedSnapshot(running: Array(remaining)),
        targets: target,
        now: t0.addingTimeInterval(Double(i + 1)),
        activeWorkspaceId: ws,
        retainedRuntimeIds: [retainedEntry.id])
    }
    let stopped = store.entries(for: ws)
    XCTAssertEqual(stopped.count, 4, "停止上限は最大 4 件")
    let stoppedPorts = Set(stopped.map(\.port))
    XCTAssertTrue(stoppedPorts.contains(3000), "選択中停止エントリを保護")
    XCTAssertTrue(stoppedPorts.contains(3001), "ランタイム保持中停止エントリを保護")
    XCTAssertTrue(stoppedPorts.contains(3005))
    XCTAssertTrue(stoppedPorts.contains(3004))

    // 稼働 15 件なら停止残枠は 1 件（選択中 3000 が残る）。
    let fifteen = (0..<15).map {
      makeServer(root: "/repo", port: UInt16(4000 + $0), isBaseline: true)
    }
    _ = store.project(
      snapshot: BrowserLiveObservedSnapshot(running: fifteen),
      targets: target, now: t0.addingTimeInterval(20),
      activeWorkspaceId: ws, retainedRuntimeIds: [retainedEntry.id])
    XCTAssertEqual(store.entries(for: ws).count, 16)
    XCTAssertEqual(store.runningCount(for: ws), 15)
    XCTAssertEqual(store.entries(for: ws).last?.port, 3000)
  }

  @MainActor
  func testMonitorDrivesSingleTimerDelaysBaselineUntilRootsAndRescansOnVisible() {
    let manual = ManualClock()
    let timers = manual.makeTimers()
    let scanner = StubScanner()
    let prober = StubProber(result: .html(resolvedHost: nil))
    let id = BrowserLiveProcessIdentity(pid: 777, startSec: 1, startUsec: 0)
    scanner.sockets = [makeSocket(root: "/repo", port: 5173, identity: id)]

    let monitor = SystemBrowserLiveMonitor(
      scanner: scanner, prober: prober, clock: timers.clock)
    var snapshots: [BrowserLiveObservedSnapshot] = []
    monitor.onSnapshot = { snapshots.append($0) }

    // 空 roots のまま start しても baseline スキャンを消費しない。
    monitor.start()
    XCTAssertEqual(scanner.scanCount, 0)
    XCTAssertTrue(manual.scheduled.isEmpty)

    monitor.updateWatchedRoots(["/repo"])
    pumpMain(
      until: { scanner.scanCount == 1 && manual.scheduled.count == 1 },
      timeout: 5, "初回走査と単一タイマー予約")

    // 0.8s デバウンス満了でプローブ→baseline 稼働スナップショットが届く。
    manual.advance(by: 0.8)
    pumpMain(
      until: { snapshots.last?.running.count == 1 && manual.scheduled.count == 1 },
      timeout: 5, "出現デバウンス満了後の baseline 昇格と単一タイマー維持")
    XCTAssertEqual(snapshots.last?.running.first?.isBaseline, true)

    // 不可視でタイマー停止、復帰で即走査。
    monitor.updateVisibility(.hidden)
    XCTAssertTrue(manual.scheduled.isEmpty)
    let beforeResume = scanner.scanCount
    monitor.updateVisibility(.backgroundVisible)
    pumpMain(
      until: { scanner.scanCount == beforeResume + 1 && manual.scheduled.count == 1 },
      timeout: 5, "不可視復帰時の即時走査と単一タイマー予約")

    monitor.stop()
    XCTAssertTrue(manual.scheduled.isEmpty)
  }

  func makeSocket(
    root: String,
    host: String = "localhost",
    port: UInt16,
    identity: BrowserLiveProcessIdentity,
    addresses: [BrowserLiveProbeAddress] = [.ipv4("127.0.0.1")]
  ) -> BrowserLiveListeningSocket {
    BrowserLiveListeningSocket(
      worktreeRoot: root, displayHost: host, port: port,
      identity: identity, probeAddresses: addresses)
  }

  func makeServer(
    root: String,
    host: String = "localhost",
    port: UInt16,
    isBaseline: Bool,
    pid: pid_t? = nil
  ) -> BrowserLiveObservedServer {
    BrowserLiveObservedServer(
      key: BrowserLiveObservedKey(
        worktreeRoot: root, baseHost: BrowserLivePortFilter.baseHost(for: host), port: port),
      displayHost: host,
      identity: BrowserLiveProcessIdentity(pid: pid ?? pid_t(port), startSec: 1, startUsec: 0),
      url: BrowserLivePortFilter.serverURL(displayHost: host, port: port)!,
      isBaseline: isBaseline)
  }
}

private final class StubScanner: BrowserLiveProcessScanning, @unchecked Sendable {
  private let lock = NSLock()
  private var storedSockets: [BrowserLiveListeningSocket] = []
  private var count = 0

  var sockets: [BrowserLiveListeningSocket] {
    get { lock.withLock { storedSockets } }
    set { lock.withLock { storedSockets = newValue } }
  }

  var scanCount: Int { lock.withLock { count } }

  func scan(
    watchedRoots: Set<String>,
    preferredPIDsByKey: [BrowserLiveObservedKey: pid_t]
  ) -> [BrowserLiveListeningSocket] {
    lock.withLock {
      count += 1
      return storedSockets.filter { watchedRoots.contains($0.worktreeRoot) }
    }
  }
}

private struct StubProber: BrowserLiveHTTPProbing {
  let result: BrowserLiveProbeResult
  func probe(
    addresses: [BrowserLiveProbeAddress], displayHost: String, port: UInt16
  ) -> BrowserLiveProbeResult {
    result
  }
}
