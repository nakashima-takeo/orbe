import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 全候補枯渇の回復待ち（タイマー・バックオフ・判定材料の変更による即時の再判定・`claude` の裏取り・新しい入力での
/// 解除）の契約を守る。
///
/// 壊れると何が起きるか: 回復しても会話が止まったまま再開しない、回復していない CLI へ引き継いで履歴を汚す、
/// 判定材料と無関係な通知のたびに利用枠を取り直す、待機中の会話へ新しい入力を送っても届かない。
extension HarnessAutoFallbackEngineTests {
  /// 次のターンの前に全候補が上限に達していれば、配信せずに回復待ちへ移り、最短の解除時刻＋5 秒に再確認を予約する。
  /// 再確認で回復していれば優先順の先頭から再開し、置いておいた入力を配信する。
  func testUndeliveredExhaustionWaitsAndTimerResumesAfterRecovery() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude), Support.fake(.codex)])
    defer { Support.shutdown(hub) }
    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    world.exhaust(.claude, resetsIn: 600)
    world.exhaust(.codex, resetsIn: 1_200)
    hub.submitHuman("!say 回復後")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
    XCTAssertEqual(Probe.deliveredCount(hub), 1, "回復待ちの間は配信しない")
    XCTAssertEqual(hub.queuedHumanInputs, ["!say 回復後"], "配信を待つ入力は予約の行に出す")
    XCTAssertFalse(hub.queuesHumanInput, "新しく送る入力は待機を解くので、予約にならない")
    XCTAssertEqual(world.pendingTimers.map(\.fireAt), [world.now.addingTimeInterval(605)])
    XCTAssertEqual(
      hub.sessionSnapshot(id: "s1")?.recoveryWait?.earliestRecoveryAt,
      world.now.addingTimeInterval(600))

    world.refreshedQuotas = [
      [.claude: HarnessFallbackWorld.quota(.claude, percent: 10, resetsIn: 600)]
    ]
    world.liveVerifiedKinds = [.claude]
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertEqual(world.refreshRequests, [[.claude, .codex]])
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(Probe.handoffs(hub).isEmpty, "回復した現在の CLI のまま再開する")
    XCTAssertEqual(Probe.deliveredCount(hub), 2)
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("再開したターンは完了する: \(Probe.outcomes(hub))")
    }
  }

  /// 再確認で未回復なら 1 分・3 分・5 分（以降 5 分）の間隔で再確認を予約し直す。
  func testRecoveryBackoffWhenStillExhausted() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude)])
    defer { Support.shutdown(hub) }
    world.exhaust(.claude, resetsIn: nil)
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")

    var fireOffsets = world.pendingTimers.map { $0.fireAt.timeIntervalSince(world.now) }
    for expectedCount in 2...4 {
      world.fireLatestTimer()
      pumpMain(
        until: { world.timers.count == expectedCount && world.pendingTimers.count == 1 },
        timeout: Support.timeout, "再確認 \(expectedCount - 1) 回目の予約")
      fireOffsets += world.pendingTimers.map { $0.fireAt.timeIntervalSince(world.now) }
    }

    XCTAssertEqual(fireOffsets, [300, 60, 180, 300])
    XCTAssertEqual(world.refreshRequests.count, 3)
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    XCTAssertEqual(Probe.exhaustedLogs(hub).count, 1, "再確認ごとに枯渇ログを重ねない")
  }

  /// 判定材料の変更通知は、使えるようになった候補があるときだけ前倒しで再判定する（利用枠は取り直さない）。
  /// 再判定で別 CLI が使えれば、回復待ちからの再開として引き継ぐ。
  func testPolicyChangeReevaluatesOnlyOnTrueTransition() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude), Support.fake(.codex)])
    defer { Support.shutdown(hub) }
    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    world.exhaust(.claude)
    world.exhaust(.codex)
    hub.submitHuman("!say 再判定後")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
    let initialTimers = world.pendingTimers.map(\.fireAt)

    hub.handleFallbackPolicyChange(.settings)
    hub.handleFallbackPolicyChange(.usage(.claude))
    XCTAssertNil(
      hub.rootSession.recoveryWait?.pendingProbe, "使えるようになった候補が無ければ再判定しない")
    XCTAssertEqual(world.pendingTimers.map(\.fireAt), initialTimers)

    world.recover(.codex)
    hub.handleFallbackPolicyChange(.usage(.codex))
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertTrue(world.refreshRequests.isEmpty, "判定材料の変更では利用枠を取り直さない")
    let handoff = try XCTUnwrap(Probe.handoffs(hub).first)
    XCTAssertEqual(handoff.toKind, .codex)
    XCTAssertTrue(handoff.recoveredFromWait)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("再開したターンは完了する: \(Probe.outcomes(hub))")
    }
  }

  /// 回復待ちから未接続の `claude` へ引き継ぐときは、確定前に新しい接続で利用枠を取り直す。まだ上限なら引き継ぎを
  /// 無傷で破棄し（境界ログも CLI の交代も残さない）、待機を続ける。
  func testClaudeHandoffFromRecoveryIsVerifiedAndAbandonedWhenStillExhausted() throws {
    let exhaustedJSON =
      #"{"pools":[{"poolId":"plan","state":"exhausted","meters":["#
      + #"{"meterId":"five_hour","usedPercent":100,"window":"PT5H"}]}]}"#
    let (hub, world) = try startHub(
      kind: .codex, chain: [Support.fake(.codex), Support.fake(.claude)],
      launcher: Support.fakeLauncher(argsByKind: [.claude: ["--quota-json", exhaustedJSON]]))
    defer { Support.shutdown(hub) }
    hub.onUsageSignal = { signal in
      if case .quotaStatusUpdated(kind: .claude, _) = signal { world.exhaust(.claude) }
    }
    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    world.exhaust(.codex)
    world.exhaust(.claude)
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")

    world.recover(.claude)
    world.fireLatestTimer()
    pumpMain(
      until: { world.timers.count == 2 && world.pendingTimers.count == 1 },
      timeout: Support.timeout, "未回復の裏取りの後の再予約")

    XCTAssertTrue(Probe.handoffs(hub).isEmpty, "未回復なら引き継ぎを確定しない")
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    XCTAssertEqual(Probe.deliveredCount(hub), 1)
  }

  /// 回復待ちの親へ新しい入力を送ると待機を解き、未完のターンを中断として閉じてから新しい入力を配信する。
  func testNewInputReleasesDeliveredRootRecoveryWait() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude)])
    defer { Support.shutdown(hub) }
    hub.submitHuman("!say 途中\n!prompt-error -32003 {}")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")

    hub.submitHuman("!say 新しい入力")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty)
    let entries = Probe.entries(hub)
    let cancelIndex = try XCTUnwrap(
      entries.firstIndex {
        if case .cancelled(cause: .interrupt, _) = $0 { return true }
        return false
      })
    let lastDelivery = try XCTUnwrap(
      entries.lastIndex {
        if case .delivered = $0 { return true }
        return false
      })
    XCTAssertLessThan(cancelIndex, lastDelivery, "未完のターンを閉じてから新しい入力を配信する")
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("新しいターンは完了する: \(Probe.outcomes(hub))")
    }
  }

  func testAConversationWhoseNextCLIWasNeverPromptedReopensInANewSession() throws {
    for hasEarlierTurn in [true, false] {
      let world = HarnessFallbackWorld(chain: [Support.fake(.claude), Support.fake(.codex)])
      let store = HarnessConversationStore.open()
      defer { store.close() }
      let hub = try Support.awaitMain {
        try await HarnessHub.start(
          Support.makeOptions(
            model: "fake-small", origin: .job,
            launcher: { kind in
              if kind == .codex { world.exhaust(.codex) }
              return try await Support.fakeLauncher()(kind)
            }, store: store))
      }
      world.install(on: hub)
      if hasEarlierTurn {
        hub.submitHuman("!say 1 回目")
        Support.waitForOutcomes(in: hub, atLeast: 1)
      }
      world.exhaust(.claude)
      hub.submitHuman("!say 待機")
      pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
      XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex], "前提")
      Support.shutdown(hub)

      XCTAssertEqual(try methodToReopen(hub, from: store), "session/new", "\(hasEarlierTurn)")
    }
  }

  func testAConversationHandedOffMidTurnReopensInItsSession() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let (hub, _) = try startHub(
      chain: [Support.fake(.claude), Support.fake(.codex)], store: store)
    hub.submitHuman("!prompt-error-on claude/fake-small -32003 {}\n!say 引き継ぎ後")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex], "前提")
    Support.shutdown(hub)

    XCTAssertEqual(try methodToReopen(hub, from: store), "session/resume")
  }

  private func methodToReopen(
    _ hub: HarnessHub, from store: HarnessConversationStore
  ) throws -> String? {
    let dump = TestScratch.caseDir.appendingPathComponent("reopened-session.json").path
    let launcher = Support.fakeLauncher(argsByKind: [.codex: ["--dump-session", dump]])
    let reopened = try Support.awaitMain {
      try await HarnessHub.resume(
        saved: store.loadConversation(id: hub.conversationId),
        options: Support.makeResumeOptions(launcher: launcher, store: store))
    }
    defer { Support.shutdown(reopened) }
    return try HarnessTestSupport.readJSON(atPath: dump)["method"]?.stringValue
  }
}
