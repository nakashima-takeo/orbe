import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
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
    XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), ["!say 回復後"], "配信を待つ入力は予約の行に出す")
    XCTAssertFalse(hub.queuesHumanInput, "新しく送る入力は待機を解くので、予約にならない")
    XCTAssertEqual(world.pendingTimers.map(\.fireAt), [world.now.addingTimeInterval(605)])
    XCTAssertEqual(
      hub.sessionSnapshot(id: "s1")?.recoveryWait?.earliestRecoveryAt,
      world.now.addingTimeInterval(600))

    world.refreshedQuotas = [
      [.claude: HarnessFallbackWorld.quota(.claude, percent: 10, resetsIn: 600)]
    ]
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

  func testRecoveredTurnContinuesWithoutRepeatingTheOriginalRequest() throws {
    let log = HarnessPromptLog()
    let (hub, world) = try startHub(
      chain: [Support.fake(.claude)],
      launcher: Support.fakeLauncher(defaultArgs: log.launchArguments))
    defer { Support.shutdown(hub) }
    let request = "!say 前半\n!prompt-error -32003 {}"
    hub.submitHuman(request)
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")

    world.recover(.claude)
    world.fireLatestTimer()
    pumpMain(until: { log.texts.count == 2 }, timeout: Support.timeout, "回復後のプロンプトが CLI に届く")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertEqual(log.texts.first, request)
    XCTAssertEqual(log.texts.last?.contains("前半"), false, "済んだ作業をやり直させない")
    XCTAssertEqual(Probe.deliveredCount(hub), 1, "同じ論理ターンを続け、配信を重ねない")
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("再開したターンは完了する: \(Probe.outcomes(hub))")
    }
  }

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

  func testUsageNotesDoNotExtendTheCycleOrReleaseTheRecoveryWait() throws {
    let models = ["fake-small", "fake-large"]
    func chain(note: String) -> [HarnessFallbackCandidate] {
      models.map { HarnessFallbackCandidate(kind: .claude, model: $0, note: note) }
    }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let store = runtime.configStore
    try store.setGlobalFallbackPriority(chain(note: "設計"))
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(kind: .claude, model: "fake-small"))
    }
    hub.fallbackLaunchContextProvider = {
      .init(config: store.snapshot(), policy: HarnessFallbackFixtures.policy())
    }
    hub.submitHuman("!prompt-error -32003 {}")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
    XCTAssertEqual(Probe.modelSwitches(hub).count, 1, "用途メモがあっても優先順は 1 周まで")

    let generation = try XCTUnwrap(hub.rootSession.recoveryWait?.generation)
    try store.setGlobalFallbackPriority(chain(note: "実装"))
    XCTAssertEqual(hub.rootSession.recoveryWait?.generation, generation)
    XCTAssertNil(hub.rootSession.recoveryWait?.pendingProbe)

    try store.setGlobalFallbackPriority(chain(note: "実装") + [Support.fake(.codex)])
    XCTAssertEqual(
      hub.rootSession.recoveryWait?.pendingProbe, .policyChange(.init(.config(.fallbackPriorities)))
    )
  }

  func testClaudeHandoffFromRecoveryIsVerifiedAndAbandonedWhenStillExhausted() throws {
    let exhaustedJSON =
      #"{"pools":[{"poolId":"plan","state":"exhausted","meters":["#
      + #"{"meterId":"five_hour","usedPercent":100,"window":"PT5H"}]}]}"#
    let (hub, world) = try startHub(
      kind: .codex, chain: [Support.fake(.codex), Support.fake(.claude)],
      launcher: Support.fakeLauncher(argsByKind: [.claude: ["--quota-json", exhaustedJSON]]))
    defer { Support.shutdown(hub) }
    hub.onUsageSignal = { signal in
      if case .quotaStatusUpdated(kind: .claude, _, _) = signal { world.exhaust(.claude) }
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

  func testAConversationRewoundButNotYetPromptedReopensFromItsPosition() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let (hub, world) = try startHub(
      kind: .codex, chain: [Support.fake(.codex)],
      launcher: Support.fakeLauncher(defaultArgs: ["--context-positions"]), store: store)
    for count in 1...2 {
      hub.submitHuman("!say \(count) 回目")
      Support.waitForOutcomes(in: hub, atLeast: count)
    }
    world.exhaust(.codex)
    let last = try XCTUnwrap(HarnessRewindPoint.all(in: Probe.entries(hub)).last)
    try Support.awaitMain { try await hub.rewind(to: last.entryIndex, sending: "!say 直した") }
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
    Support.shutdown(hub)

    XCTAssertEqual(try methodToReopen(hub, from: store), "session/fork")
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
