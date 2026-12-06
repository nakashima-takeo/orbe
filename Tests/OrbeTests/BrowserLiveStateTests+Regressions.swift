import Foundation
import XCTest

@testable import Orbe

/// `BrowserLiveEngine` / `BrowserLiveStore` の回帰契約:
/// 浮動小数点丸め下でのデバウンス成立、新 PID 無停止置換検証と `isBaseline` 継承、
/// 動的 `displayHost` 切替と `resolvedHost` 採用、worktree 別 `baselinedRoots`、
/// 同一 workspace 内複数 worktree の同ポート分離と離脱メタデータ回収を守る。
extension BrowserLiveStateTests {
  func testEngineDebounceFiresAtExactDeadlineDespiteFloatingPointRounding() throws {
    let id1 = BrowserLiveProcessIdentity(pid: 1001, startSec: 1, startUsec: 0)
    let id2 = BrowserLiveProcessIdentity(pid: 1002, startSec: 2, startUsec: 0)
    let sock1 = makeSocket(root: "/repo", port: 5173, identity: id1)
    let sock2 = makeSocket(root: "/repo", port: 5173, identity: id2)

    // 出現デバウンス（0.8s）: (t + 0.8) - t < 0.8 でも t + 0.8 ちょうどでプローブが発火する。
    let appearBase = try findRoundingBase(for: 0.8)
    var engine = BrowserLiveEngine()
    XCTAssertTrue(engine.ingestScan([sock1], now: appearBase).probesToRun.isEmpty)
    XCTAssertEqual(engine.ingestScan([sock1], now: appearBase + 0.8).probesToRun.count, 1)
    _ = engine.applyProbeOutcomes(
      [.init(key: sock1.observedKey, identity: id1, result: .html(resolvedHost: nil))],
      now: appearBase + 0.8)

    // 置換出現デバウンス（0.8s）も同様に t + 0.8 ちょうどで発火する。
    let replaceBase = try findRoundingBase(for: 0.8, after: appearBase + 1.0)
    XCTAssertTrue(engine.ingestScan([sock2], now: replaceBase).probesToRun.isEmpty)
    XCTAssertEqual(engine.ingestScan([sock2], now: replaceBase + 0.8).probesToRun.count, 1)

    // 消失・置換中消失デバウンス: 非 2 進小数（1.2s）で (t + 1.2) - t < 1.2 でも t + 1.2 ちょうどで除去。
    let customConfig = BrowserLiveEngine.Config(
      foregroundInterval: 2.0, backgroundVisibleInterval: 5.0,
      appearDebounce: 0.8, disappearDebounce: 1.2,
      retryDelays: [2.0, 4.0, 8.0], maxProbesPerScan: 8)
    try assertDisappearRounding(config: customConfig, sock1: sock1, sock2: sock2)
  }

  private func assertDisappearRounding(
    config: BrowserLiveEngine.Config,
    sock1: BrowserLiveListeningSocket,
    sock2: BrowserLiveListeningSocket
  ) throws {
    let missBase = try findRoundingBase(for: config.disappearDebounce)
    var engine = BrowserLiveEngine(config: config)
    _ = engine.ingestScan([sock1], now: missBase + (-2.0))
    _ = engine.ingestScan([sock1], now: missBase + (-1.0))
    _ = engine.applyProbeOutcomes(
      [.init(key: sock1.observedKey, identity: sock1.identity, result: .html(resolvedHost: nil))],
      now: missBase + (-1.0))

    XCTAssertEqual(engine.ingestScan([], now: missBase).snapshot.running.count, 1)
    XCTAssertTrue(
      engine.ingestScan([], now: missBase + config.disappearDebounce).snapshot.running.isEmpty,
      "消失デバウンスが missBase + duration ちょうどで成立する")

    // 置換検証中の消失でも originalMissingSince + duration ちょうどで除去される。
    let repMissBase = try findRoundingBase(for: config.disappearDebounce, after: missBase + 3.0)
    _ = engine.ingestScan([sock1], now: repMissBase + (-2.0))
    _ = engine.ingestScan([sock1], now: repMissBase + (-1.0))
    _ = engine.applyProbeOutcomes(
      [.init(key: sock1.observedKey, identity: sock1.identity, result: .html(resolvedHost: nil))],
      now: repMissBase + (-1.0))
    _ = engine.ingestScan([], now: repMissBase)
    let replacing = engine.ingestScan([sock2], now: repMissBase + 0.3)
    XCTAssertEqual(replacing.snapshot.running.count, 1, "前提: 置換検証中は旧稼働が維持される")
    XCTAssertTrue(
      engine.ingestScan([], now: repMissBase + config.disappearDebounce).snapshot.running.isEmpty,
      "置換中消失デバウンスが originalMissingSince + duration ちょうどで成立する")
  }

  func testEngineReplacementPreservesRunningAndBaselineAcrossPIDRestart() {
    let base = TimerClock.uptime.now()
    let id1 = BrowserLiveProcessIdentity(pid: 2001, startSec: 1, startUsec: 0)
    let id2 = BrowserLiveProcessIdentity(pid: 2002, startSec: 2, startUsec: 0)
    let idCached = BrowserLiveProcessIdentity(pid: 2003, startSec: 3, startUsec: 0)
    var engine = BrowserLiveEngine()
    engine.updateWatchedRoots(["/repo", "/seed"])

    // 1. baseline 稼働中のサーバーへ未キャッシュ新 PID が到来してもチラつかず isBaseline を継承する。
    let s1 = makeSocket(root: "/repo", port: 5173, identity: id1)
    promote(&engine, socket: s1, scannedRoots: ["/repo", "/seed"], at: base)
    XCTAssertEqual(engine.snapshot.running.first?.isBaseline, true)

    let s2 = makeSocket(root: "/repo", port: 5173, identity: id2)
    let tReplace = base + 2.0
    let tReplaceProbe = tReplace + engine.config.appearDebounce
    let pending = engine.ingestScan([s2], scannedRoots: ["/repo", "/seed"], now: tReplace)
    XCTAssertTrue(pending.probesToRun.isEmpty)
    XCTAssertEqual(pending.snapshot.running.map(\.identity), [id1], "出現デバウンス中も旧稼働を維持")

    let probing = engine.ingestScan([s2], scannedRoots: ["/repo", "/seed"], now: tReplaceProbe)
    XCTAssertEqual(probing.probesToRun.count, 1)
    XCTAssertEqual(probing.snapshot.running.map(\.identity), [id1], "プローブ中も旧稼働を維持")

    // .replacingProbing 中に cancelInFlightProbes() しても再プローブで無停止昇格できる。
    engine.cancelInFlightProbes()
    let reprobing = engine.ingestScan(
      [s2], scannedRoots: ["/repo", "/seed"], now: tReplaceProbe + 0.05)
    XCTAssertEqual(reprobing.probesToRun.count, 1)
    let swapped = engine.applyProbeOutcomes(
      [.init(key: s2.observedKey, identity: id2, result: .html(resolvedHost: nil))],
      now: tReplaceProbe + 0.1)
    XCTAssertEqual(swapped.snapshot.running.map(\.identity), [id2])
    XCTAssertEqual(swapped.snapshot.running.first?.isBaseline, true, "新 PID 昇格後も isBaseline を継承")

    // 2. キャッシュ済み .html の新 PID は即時無停止置換し isBaseline を継承する。
    let seedSock = makeSocket(root: "/seed", port: 5173, identity: idCached)
    let tSeed = base + 4.0
    let tSeedProbe = tSeed + engine.config.appearDebounce
    _ = engine.ingestScan([s2, seedSock], scannedRoots: ["/repo", "/seed"], now: tSeed)
    _ = engine.ingestScan([s2, seedSock], scannedRoots: ["/repo", "/seed"], now: tSeedProbe)
    _ = engine.applyProbeOutcomes(
      [.init(key: seedSock.observedKey, identity: idCached, result: .html(resolvedHost: nil))],
      now: tSeedProbe + 0.05)
    let cachedReplacement = makeSocket(root: "/repo", port: 5173, identity: idCached)
    let instant = engine.ingestScan(
      [cachedReplacement], scannedRoots: ["/repo", "/seed"], now: base + 5.0)
    XCTAssertTrue(instant.probesToRun.isEmpty, "キャッシュ済み .html は再プローブなしで即時置換")
    XCTAssertEqual(
      instant.snapshot.running.first { $0.worktreeRoot == "/repo" }?.identity, idCached)
    XCTAssertEqual(instant.snapshot.running.first { $0.worktreeRoot == "/repo" }?.isBaseline, true)
  }

  func testEngineReplacementHandlesNonHTMLDisappearFallbackAndRetryableDemotion() {
    let base = TimerClock.uptime.now()
    let id1 = BrowserLiveProcessIdentity(pid: 2101, startSec: 1, startUsec: 0)
    let id2 = BrowserLiveProcessIdentity(pid: 2102, startSec: 2, startUsec: 0)
    let id3 = BrowserLiveProcessIdentity(pid: 2103, startSec: 3, startUsec: 0)
    let s1 = makeSocket(root: "/repo", port: 3000, identity: id1)
    let s2 = makeSocket(root: "/repo", port: 3000, identity: id2)
    let s3 = makeSocket(root: "/repo", port: 3000, identity: id3)

    // 1. 置換中消失: 元の missingSince から 1.0s 未満は .pendingDisappear へ復帰し満了で除去。
    var engine = BrowserLiveEngine()
    promote(&engine, socket: s1, at: base)
    let tMiss = base + 2.0
    _ = engine.ingestScan([], now: tMiss)
    _ = engine.ingestScan([s2], now: tMiss + 0.4)
    let reverted = engine.ingestScan([], now: tMiss + 0.8)
    XCTAssertEqual(reverted.snapshot.running.map(\.identity), [id1], "猶予未満なら旧稼働を維持")
    let expired = engine.ingestScan([], now: tMiss + engine.config.disappearDebounce)
    XCTAssertTrue(expired.snapshot.running.isEmpty, "元の消失時刻から 1.0s で除去")

    // 2. 置換候補が .nonHTML 確定なら旧稼働を終了する。
    promote(&engine, socket: s1, at: base + 5.0)
    let tReject = base + 7.0
    let tRejectProbe = tReject + engine.config.appearDebounce
    _ = engine.ingestScan([s2], now: tReject)
    _ = engine.ingestScan([s2], now: tRejectProbe)
    let rejected = engine.applyProbeOutcomes(
      [.init(key: s2.observedKey, identity: id2, result: .nonHTML)], now: tRejectProbe + 0.05)
    XCTAssertTrue(rejected.snapshot.running.isEmpty)

    // 3. 置換候補が .retryable なら旧稼働を終了して通常 .pendingAppear リトライへ降格する。
    promote(&engine, socket: s1, at: base + 10.0)
    let tDemote = base + 12.0
    let tDemoteProbe = tDemote + engine.config.appearDebounce
    let tRetryStart = tDemoteProbe + 0.05
    _ = engine.ingestScan([s3], now: tDemote)
    _ = engine.ingestScan([s3], now: tDemoteProbe)
    let demoted = engine.applyProbeOutcomes(
      [.init(key: s3.observedKey, identity: id3, result: .retryable)], now: tRetryStart)
    XCTAssertTrue(demoted.snapshot.running.isEmpty, ".retryable 時は旧稼働を落として降格する")
    let retryDelay = engine.config.retryDelays[0]
    XCTAssertTrue(
      engine.ingestScan([s3], now: tRetryStart + (retryDelay - 0.15)).probesToRun.isEmpty)
    XCTAssertEqual(engine.ingestScan([s3], now: tRetryStart + retryDelay).probesToRun.count, 1)
  }

  func testEngineDynamicDisplayHostSwitchAndResolvedHostAdoption() {
    let base = TimerClock.uptime.now()
    let id = BrowserLiveProcessIdentity(pid: 3001, startSec: 1, startUsec: 0)
    var engine = BrowserLiveEngine()
    let localhostSock = makeSocket(root: "/repo", host: "localhost", port: 5174, identity: id)
    promote(&engine, socket: localhostSock, at: base)
    XCTAssertEqual(engine.snapshot.running.first?.isBaseline, true)

    // displayHost が localhost ⇄ 127.0.0.1 ⇄ ::1 で切り替わっても同一個体・isBaseline 維持・再プローブなし。
    for (offset, host, expectedURL) in [
      (2.0, "127.0.0.1", "http://127.0.0.1:5174/"),
      (4.0, "::1", "http://[::1]:5174/"),
      (6.0, "localhost", "http://localhost:5174/"),
    ] {
      let sock = makeSocket(root: "/repo", host: host, port: 5174, identity: id)
      let update = engine.ingestScan([sock], now: base + offset)
      XCTAssertTrue(update.probesToRun.isEmpty)
      XCTAssertEqual(update.snapshot.running.count, 1)
      XCTAssertEqual(update.snapshot.running.first?.displayHost, host)
      XCTAssertEqual(update.snapshot.running.first?.url.absoluteString, expectedURL)
      XCTAssertEqual(update.snapshot.running.first?.isBaseline, true)
    }

    // socket.displayHost == "localhost" 時は resolvedHost を採用し、非 localhost 時は socketHost を優先する。
    let idMulti = BrowserLiveProcessIdentity(pid: 3002, startSec: 1, startUsec: 0)
    let multiSock = makeSocket(
      root: "/repo", host: "localhost", port: 5175, identity: idMulti,
      addresses: [.ipv6("::1"), .ipv4("127.0.0.1")])
    let tMulti = base + 10.0
    let tMultiProbe = tMulti + engine.config.appearDebounce
    _ = engine.ingestScan([multiSock], now: tMulti)
    _ = engine.ingestScan([multiSock], now: tMultiProbe)
    let resolved = engine.applyProbeOutcomes(
      [
        .init(
          key: multiSock.observedKey, identity: idMulti, result: .html(resolvedHost: "127.0.0.1"))
      ],
      now: tMultiProbe + 0.05)
    let adopted = resolved.snapshot.running.first { $0.port == 5175 }
    XCTAssertEqual(adopted?.displayHost, "127.0.0.1")
    XCTAssertEqual(adopted?.url.absoluteString, "http://127.0.0.1:5175/")
    let refreshed = engine.ingestScan([multiSock], now: base + 12.0)
    XCTAssertEqual(refreshed.snapshot.running.first { $0.port == 5175 }?.displayHost, "127.0.0.1")

    let idLiteral = BrowserLiveProcessIdentity(pid: 3003, startSec: 1, startUsec: 0)
    let literalSock = makeSocket(
      root: "/repo", host: "::1", port: 5176, identity: idLiteral, addresses: [.ipv6("::1")])
    let tLiteral = base + 14.0
    let tLiteralProbe = tLiteral + engine.config.appearDebounce
    _ = engine.ingestScan([literalSock], now: tLiteral)
    _ = engine.ingestScan([literalSock], now: tLiteralProbe)
    let literalApplied = engine.applyProbeOutcomes(
      [
        .init(
          key: literalSock.observedKey, identity: idLiteral,
          result: .html(resolvedHost: "127.0.0.1"))
      ],
      now: tLiteralProbe + 0.05)
    XCTAssertEqual(literalApplied.snapshot.running.first { $0.port == 5176 }?.displayHost, "::1")
  }

  func testEngineBaselinesEachWorktreeRootIndependentlyAndSkipsUnscannedRoots() {
    let base = TimerClock.uptime.now()
    var engine = BrowserLiveEngine()
    engine.updateWatchedRoots(["/repo/a"])
    _ = engine.ingestScan([], scannedRoots: ["/repo/a"], now: base)
    XCTAssertEqual(engine.baselinedRoots, ["/repo/a"])

    // 後から追加した /repo/b の既存サーバーは baseline、既存 /repo/a の新規サーバーは非 baseline。
    engine.updateWatchedRoots(["/repo/a", "/repo/b"])
    let sockA = makeSocket(
      root: "/repo/a", port: 4001,
      identity: BrowserLiveProcessIdentity(pid: 4001, startSec: 1, startUsec: 0))
    let sockB = makeSocket(
      root: "/repo/b", port: 4002,
      identity: BrowserLiveProcessIdentity(pid: 4002, startSec: 1, startUsec: 0))
    let tAdded = base + 1.0
    let tAddedProbe = tAdded + engine.config.appearDebounce
    _ = engine.ingestScan([sockA, sockB], scannedRoots: ["/repo/a", "/repo/b"], now: tAdded)
    _ = engine.ingestScan([sockA, sockB], scannedRoots: ["/repo/a", "/repo/b"], now: tAddedProbe)
    let first = engine.applyProbeOutcomes(
      [
        .init(key: sockA.observedKey, identity: sockA.identity, result: .html(resolvedHost: nil)),
        .init(key: sockB.observedKey, identity: sockB.identity, result: .html(resolvedHost: nil)),
      ],
      now: tAddedProbe + 0.05)
    XCTAssertEqual(first.snapshot.running.first { $0.worktreeRoot == "/repo/a" }?.isBaseline, false)
    XCTAssertEqual(first.snapshot.running.first { $0.worktreeRoot == "/repo/b" }?.isBaseline, true)

    // /repo/b を外して再加入したときも再 baseline される。
    engine.updateWatchedRoots(["/repo/a"])
    XCTAssertFalse(engine.baselinedRoots.contains("/repo/b"))
    engine.updateWatchedRoots(["/repo/a", "/repo/b"])
    let sockB2 = makeSocket(
      root: "/repo/b", port: 4003,
      identity: BrowserLiveProcessIdentity(pid: 4003, startSec: 1, startUsec: 0))
    promote(&engine, socket: sockB2, scannedRoots: ["/repo/a", "/repo/b"], at: base + 4.0)
    XCTAssertEqual(
      engine.snapshot.running.first { $0.worktreeRoot == "/repo/b" }?.isBaseline, true,
      "再加入した worktree の初回走査は再び baseline 扱い")

    // 走査中に追加された /repo/c は scannedRoots に含まれない先行走査で誤確定しない。
    engine.updateWatchedRoots(["/repo/a", "/repo/c"])
    _ = engine.ingestScan([], scannedRoots: ["/repo/a"], now: base + 6.0)
    XCTAssertFalse(engine.baselinedRoots.contains("/repo/c"))
    let sockC = makeSocket(
      root: "/repo/c", port: 4004,
      identity: BrowserLiveProcessIdentity(pid: 4004, startSec: 1, startUsec: 0))
    promote(&engine, socket: sockC, scannedRoots: ["/repo/a", "/repo/c"], at: base + 7.0)
    XCTAssertEqual(engine.snapshot.running.first { $0.worktreeRoot == "/repo/c" }?.isBaseline, true)
  }

  @MainActor
  func testStoreSeparatesWorktreesOnSamePortPreservesDynamicHostAndReclaimsDetachedMetadata() throws
  {
    let store = BrowserLiveStore()
    let ws = UUID()
    let t0 = Date(timeIntervalSince1970: 5_000)
    let both = [BrowserLiveWorkspaceTarget(workspaceId: ws, roots: ["/repo/wt-a", "/repo/wt-b"])]

    // 1. 同一 workspace 内 2 worktree の同ポート並立: 別 UUID で手動閉鎖が波及しない。
    let sA = makeServer(root: "/repo/wt-a", port: 5173, isBaseline: false, pid: 501)
    let sB = makeServer(root: "/repo/wt-b", port: 5173, isBaseline: true, pid: 502)
    _ = store.project(
      snapshot: BrowserLiveObservedSnapshot(running: [sA, sB]),
      targets: both, now: t0, activeWorkspaceId: ws)
    let eA = try XCTUnwrap(store.entries(for: ws).first { $0.worktreeRoot == "/repo/wt-a" })
    let eB = try XCTUnwrap(store.entries(for: ws).first { $0.worktreeRoot == "/repo/wt-b" })
    XCTAssertNotEqual(eA.id, eB.id)

    _ = store.closeRunningEntry(eA.id, in: ws)
    XCTAssertTrue(store.isManuallyClosed(eA.endpointKey))
    XCTAssertFalse(store.isManuallyClosed(eB.endpointKey))

    // 2. displayHost が localhost ⇄ 127.0.0.1 / ::1 に切り替わっても UUID・停止非生成・手動閉鎖/baseline を維持。
    let sASwitched = makeServer(
      root: "/repo/wt-a", host: "127.0.0.1", port: 5173, isBaseline: false, pid: 501)
    let sBSwitched = makeServer(
      root: "/repo/wt-b", host: "::1", port: 5173, isBaseline: true, pid: 502)
    let switched = store.project(
      snapshot: BrowserLiveObservedSnapshot(running: [sASwitched, sBSwitched]),
      targets: both, now: t0.addingTimeInterval(5), activeWorkspaceId: ws)
    XCTAssertNil(switched.autoOpenCandidate)
    XCTAssertEqual(store.entries(for: ws).count, 2, "偽の停止カードを増やさない")
    let eA2 = try XCTUnwrap(store.entries(for: ws).first { $0.worktreeRoot == "/repo/wt-a" })
    let eB2 = try XCTUnwrap(store.entries(for: ws).first { $0.worktreeRoot == "/repo/wt-b" })
    XCTAssertEqual(eA2.id, eA.id)
    XCTAssertEqual(eA2.displayHost, "127.0.0.1")
    XCTAssertEqual(eB2.id, eB.id)
    XCTAssertEqual(eB2.displayHost, "::1")
    XCTAssertTrue(store.isManuallyClosed(eA2.endpointKey))

    // 3. wt-a が roots から外れると manuallyClosedKeys と entryIdsByKey が回収される。
    let onlyB = [BrowserLiveWorkspaceTarget(workspaceId: ws, roots: ["/repo/wt-b"])]
    _ = store.project(
      snapshot: BrowserLiveObservedSnapshot(running: [sASwitched, sBSwitched]),
      targets: onlyB, now: t0.addingTimeInterval(10), activeWorkspaceId: ws)
    XCTAssertFalse(store.isManuallyClosed(eA.endpointKey))

    _ = store.project(
      snapshot: BrowserLiveObservedSnapshot(running: [sB]),
      targets: both, now: t0.addingTimeInterval(15), activeWorkspaceId: ws)
    let rejoined = store.project(
      snapshot: BrowserLiveObservedSnapshot(running: [sA, sB]),
      targets: both, now: t0.addingTimeInterval(20), activeWorkspaceId: ws)
    let eARejoined = try XCTUnwrap(store.entries(for: ws).first { $0.worktreeRoot == "/repo/wt-a" })
    XCTAssertNotEqual(eARejoined.id, eA.id, "離脱時に entryIdsByKey が回収され新 UUID が発行される")
    XCTAssertEqual(rejoined.autoOpenCandidate?.id, eARejoined.id, "手動閉鎖回収後は再自動オープン対象")
  }

  private func promote(
    _ engine: inout BrowserLiveEngine,
    socket: BrowserLiveListeningSocket,
    scannedRoots: Set<String>? = nil,
    at start: TimerClock.Instant
  ) {
    _ = engine.ingestScan([socket], scannedRoots: scannedRoots, now: start)
    _ = engine.ingestScan(
      [socket], scannedRoots: scannedRoots, now: start + engine.config.appearDebounce)
    _ = engine.applyProbeOutcomes(
      [.init(key: socket.observedKey, identity: socket.identity, result: .html(resolvedHost: nil))],
      now: start + engine.config.appearDebounce)
  }

  private func findRoundingBase(
    for duration: TimeInterval,
    after origin: TimerClock.Instant = TimerClock.uptime.now()
  ) throws -> TimerClock.Instant {
    for exp in 0..<45 {
      let base = origin + pow(2.0, Double(exp))
      for step in 0..<16 {
        let candidate = base + (Double(step) * 0.137)
        if candidate + duration > candidate, (candidate + duration) - candidate < duration {
          return candidate
        }
      }
    }
    return try XCTUnwrap(nil, "浮動小数点丸め基準時刻を生成できない")
  }
}
