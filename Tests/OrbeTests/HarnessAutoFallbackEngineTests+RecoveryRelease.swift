import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testPolicyChangeDoesNotPostponeScheduledProbe() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude)])
    defer { Support.shutdown(hub) }
    world.exhaust(.claude, resetsIn: nil)
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
    let scheduled = world.pendingTimers.map(\.fireAt)

    world.now = world.now.addingTimeInterval(120)
    hub.handleFallbackPolicyChange(.settings)

    XCTAssertEqual(world.pendingTimers.map(\.fireAt), scheduled, "予約を後ろへずらさない")
    XCTAssertEqual(hub.rootSession.recoveryWait?.nextProbeAt, scheduled.first)
  }

  func testNewInputDuringRefreshStartsTurnWithoutWaitingForRefresh() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude)])
    defer { Support.shutdown(hub) }
    defer { world.releaseRefresh() }
    hub.submitHuman("!say 途中\n!prompt-error -32003 {}")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")

    world.holdsRefresh = true
    world.fireLatestTimer()
    pumpMain(until: { world.isRefreshHeld }, timeout: Support.timeout, "取り直しの開始")
    hub.submitHuman("!say 新しい入力")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertTrue(world.isRefreshHeld, "前提: 取り直しはまだ終わっていない")
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("新しいターンは完了する: \(Probe.outcomes(hub))")
    }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("新しい入力"))
  }

  func testAQueuedInputFollowsTheTurnThatResumesAfterRecovery() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude)])
    defer { Support.shutdown(hub) }
    let interrupted = "!say 途中\n!prompt-error -32003 {}"
    hub.submitHuman(interrupted)
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
    let id = UUID()

    XCTAssertTrue(hub.queueHuman("!say 次", id: id))
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    XCTAssertEqual(hub.queuedHumanInputs.map(\.id), [id])

    world.recover(.claude)
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(
      Support.deliveredItems(in: hub, sessionId: "s1").map { $0.map(\.shown) },
      [[interrupted], ["!say 次"]])
  }

  func testAQueuedInputStartsOnTheNextTurnModelAfterTheResumedTurn() throws {
    let (hub, world) = try startHubWaitingForRecoveryWithNextTurnCodex()
    defer { Support.shutdown(hub) }

    XCTAssertTrue(hub.queueHuman("!say 次", id: UUID()))
    XCTAssertTrue(Probe.isWaitingRecovery(hub))

    world.recover(.claude)
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(
      Probe.outcomes(hub).map { outcome -> HarnessAgentKind? in
        guard case .completed(_, _, _, let meta) = outcome else { return nil }
        return meta?.kind
      }, [.claude, .codex], "途切れたターンは元のモデルで続け、予約は選んだモデルで始める")
  }

  func testCancellingTheLastInputToSendReleasesRecoveryWait() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude)])
    defer { Support.shutdown(hub) }
    world.exhaust(.claude)
    hub.submitHuman("!say 送る前")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
    XCTAssertTrue(hub.queueHuman("!say 次", id: UUID()))
    let ids = hub.queuedHumanInputs.map(\.id)
    XCTAssertEqual(ids.count, 2)

    XCTAssertTrue(hub.cancelQueued(ids[0]))
    XCTAssertTrue(Probe.isWaitingRecovery(hub), "ほかに待つ発言がある")

    XCTAssertTrue(hub.cancelQueued(ids[1]))
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.state, .idle)
    XCTAssertTrue(world.pendingTimers.isEmpty, "予約した再確認を取り消す")
  }

  func testCancellingAQueuedInputKeepsTheInterruptedTurnWaitingForRecovery() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude)])
    defer { Support.shutdown(hub) }
    hub.submitHuman("!say 途中\n!prompt-error -32003 {}")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
    let id = UUID()
    XCTAssertTrue(hub.queueHuman("!say 次", id: id))

    XCTAssertTrue(hub.cancelQueued(id))

    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    world.recover(.claude)
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, atLeast: 1)
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("途中のターンを続ける: \(Probe.outcomes(hub))")
    }
    XCTAssertEqual(Probe.deliveredCount(hub), 1)
  }

  func testFailedManualModelSwitchRestoresRecoveryWait() throws {
    let (hub, world) = try startHub(
      chain: [Support.fake(.claude)],
      launcher: Support.fakeLauncher(argsByKind: [.claude: ["--reject-model", "fake-large"]]))
    defer { Support.shutdown(hub) }
    hub.submitHuman("!say 途中\n!prompt-error -32003 {}")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
    let generation = hub.rootSession.recoveryWait?.generation
    let scheduled = world.pendingTimers.map(\.fireAt)
    var queuesWhileSwitching: [Bool] = []
    _ = hub.addObserver { [weak hub] _ in
      if let hub, hub.isModelSwitching { queuesWhileSwitching.append(hub.queuesHumanInput) }
    }

    let result = try Support.awaitMain { await hub.setModel("fake-large", origin: .manual) }

    XCTAssertEqual(queuesWhileSwitching.first, true)
    XCTAssertFalse(hub.queuesHumanInput)
    guard case .rejected = result else { return XCTFail("切替は失敗する: \(result)") }
    let wait = try XCTUnwrap(hub.rootSession.recoveryWait, "回復待ちを保つ")
    XCTAssertEqual(wait.generation, generation)
    XCTAssertFalse(wait.isPausedForManualSwitch)
    XCTAssertEqual(world.pendingTimers.map(\.fireAt), scheduled, "同じ時刻の再確認を予約し直す")
    XCTAssertFalse(
      Probe.entries(hub).contains {
        if case .cancelled = $0 { return true }
        return false
      }, "未完のターンを閉じない")
  }

  func testReselectingTheRunningModelClearsTheSelectionAndKeepsRecoveryWait() throws {
    let (hub, world) = try startHubWaitingForRecoveryWithNextTurnCodex()
    defer { Support.shutdown(hub) }

    let result = try Support.awaitMain { await hub.setModel("fake-small", origin: .manual) }
    XCTAssertEqual(result, .appliesNextTurn)
    XCTAssertNil(hub.nextTurnModel)

    world.recover(.claude)
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(Probe.deliveredCount(hub), 1)
    XCTAssertTrue(Probe.handoffs(hub).isEmpty)
    guard case .completed = Probe.outcomes(hub).first else {
      return XCTFail("途切れたターンを、回復後に続ける: \(Probe.outcomes(hub))")
    }
  }

  func testSucceededManualModelSwitchReleasesRecoveryWait() throws {
    let (hub, world) = try startHubWaitingForRecoveryWithNextTurnCodex()
    defer { Support.shutdown(hub) }

    let result = try Support.awaitMain { await hub.setModel("fake-large", origin: .manual) }

    XCTAssertEqual(result, .switched("fake-large"))
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty, "予約した再確認を取り消す")
    guard case .cancelled(cause: .interrupt, _) = Probe.entries(hub).last else {
      return XCTFail("未完のターンを中断として閉じる: \(String(describing: Probe.entries(hub).last))")
    }
    hub.submitHuman("!say 切替後")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("次のターンは完了する: \(Probe.outcomes(hub))")
    }
    XCTAssertEqual(Probe.deliveredCount(hub), 2)
    XCTAssertEqual(hub.rootSession.kind, .claude, "その場の切替は、先に選んだ次のターンのモデルを置き換える")
    XCTAssertEqual(hub.rootSession.currentModel, "fake-large")
  }

  func testPolicyChangeWithoutLimitCandidatesStopsRecoveryWait() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude)])
    defer { Support.shutdown(hub) }
    hub.submitHuman("!say 途中\n!prompt-error -32003 {}")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")

    world.availableAdapters = []
    hub.handleFallbackPolicyChange(.settings)
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty)
    guard case .failed(let reason, _, let detail?) = Probe.outcomes(hub).last else {
      return XCTFail("全候補枯渇の詳細付きで失敗する: \(Probe.outcomes(hub))")
    }
    XCTAssertEqual(reason, HarnessMessages.fallbackExhaustedStopReason)
    XCTAssertEqual(detail.candidates.map(\.reason), [.adapterUnavailable])
    XCTAssertNotNil(hub.rootExhaustedStopBanner)
  }

  func testSubtreeQuiesceReleasesDescendantRecoveryWait() throws {
    let hub = try startHubWithWorkerAgent()
    defer { Support.shutdown(hub) }
    let world = HarnessFallbackWorld(chain: [Support.fake(.codex)])
    world.install(on: hub)
    let grandchild = try Support.toolLine(
      "Agent", ["agent": "worker", "prompt": "!say 孫の途中\n!prompt-error -32003 {}"])
    hub.submitHuman(try Support.toolLine("Agent", ["agent": "worker", "prompt": grandchild]))
    pumpMain(
      until: { Probe.isWaitingRecovery(hub, "s3") }, timeout: Support.timeout, "孫の回復待ちへの移行")
    XCTAssertEqual(world.pendingTimers.count, 1)

    let child = try XCTUnwrap(hub.sessionList.first { $0.id == "s2" })
    hub.quiesceSubtree(root: child)

    XCTAssertFalse(Probe.isWaitingRecovery(hub, "s3"))
    XCTAssertTrue(world.pendingTimers.isEmpty, "予約した再確認を取り消す")
    guard case .cancelled(cause: .interrupt, _) = Probe.entries(hub, "s3").last else {
      return XCTFail("孫の未完のターンを中断として閉じる: \(Probe.entries(hub, "s3"))")
    }
  }

  func testDormantChildWithoutLimitCandidatesFailsWithoutTurn() throws {
    let hub = try startHubWithWorkerAgent()
    defer { Support.shutdown(hub) }
    let world = HarnessFallbackWorld(chain: [Support.fake(.codex)])
    world.install(on: hub)
    hub.submitHuman(try Support.toolLine("Agent", ["agent": "worker", "prompt": "!say 1 回目"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
      },
      timeout: Support.timeout, "子の休止")

    world.availableAdapters = [.claude]
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say 再開できない"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s2") >= 2
          && Support.outcomeCount(in: hub, sessionId: "s1") >= 4
      },
      timeout: Support.timeout, "子の失敗の報告と親の続行")

    guard case .failed(let reason, _, let detail?) = Probe.outcomes(hub, "s2").last else {
      return XCTFail("子は全候補枯渇の詳細付きで失敗する: \(Probe.outcomes(hub, "s2"))")
    }
    XCTAssertEqual(reason, HarnessMessages.fallbackExhaustedStopReason)
    XCTAssertEqual(detail.candidates.map(\.reason), [.adapterUnavailable])
    XCTAssertEqual(Probe.deliveredCount(hub, "s2"), 1, "再開のターンを配信しない")
    XCTAssertFalse(Probe.isWaitingRecovery(hub, "s2"))
    XCTAssertTrue(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.contains {
        $0.kind == .childFailed
      }, "親へ失敗を報告する")
  }

  private func startHubWaitingForRecoveryWithNextTurnCodex() throws -> (
    HarnessHub, HarnessFallbackWorld
  ) {
    let (hub, world) = try startHub(chain: [Support.fake(.claude)])
    hub.submitHuman("!permission 途中\n!prompt-error -32003 {}")
    let inquiry = try Support.waitForPermission(in: hub, title: "途中")
    try selectNextTurnCodex(in: hub)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
    XCTAssertEqual(hub.nextTurnModel?.selection.kind, .codex)
    return (hub, world)
  }
}
