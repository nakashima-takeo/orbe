import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 回復待ちの予約と解除の契約（判定材料の変更で予約を後ろへずらさないこと・取り直し中の新しい入力・親の手動の
/// モデル切替・上限到達の候補が無くなったときの即停止・サブツリーの停止・子の未配信の即停止）を守る。
///
/// 壊れると何が起きるか: 判定材料の変更が続くと再確認がいつまでも来ない、取り直しの完了まで新しい入力が
/// 始まらない、手動切替の成否で待機が壊れる・残る、回復しない候補を待ち続ける、止めた子の待機が残って
/// 勝手に再開する、子が再開できないまま親が子待ちで止まる。
extension HarnessAutoFallbackEngineTests {
  /// 判定材料の変更で予約を計算し直しても、予約済みの再確認を後ろへずらさない。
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

  /// 再確認の取り直しの途中で新しい入力が届いたら、取り直しの完了を待たずに待機を解いて新しいターンを始める。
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

  /// 回復待ちの親で手動のモデル切替が失敗したら、待機と予約を無傷で戻す。切替の実行中に送る文は
  /// 予約入力に入る。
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

  /// 回復待ちの親で手動のモデル切替が成功したら、待機を解いて未完のターンを中断として閉じ、次の入力は通常どおり始まる。
  func testSucceededManualModelSwitchReleasesRecoveryWait() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude)])
    defer { Support.shutdown(hub) }
    hub.submitHuman("!say 途中\n!prompt-error -32003 {}")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")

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
  }

  /// 判定材料の変更で上限到達の候補が無くなったら（温存中・アダプタ不可だけ）、回復を待たずに配信済みのターンを
  /// 全候補枯渇の失敗で止める。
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

  /// サブツリーを止めると、子孫の回復待ちを解いて予約を取り消し、配信済みの未完ターンを中断として閉じる。
  func testSubtreeQuiesceReleasesDescendantRecoveryWait() throws {
    let hub = try startHubWithWorkerRole()
    defer { Support.shutdown(hub) }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude)])
    world.roleChains = ["worker": [Support.fake(.codex)]]
    world.install(on: hub)
    let grandchild = try Support.toolLine(
      "Agent", ["role": "worker", "prompt": "!say 孫の途中\n!prompt-error -32003 {}"])
    hub.submitHuman(try Support.toolLine("Agent", ["role": "worker", "prompt": grandchild]))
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

  /// 休止中の子を再開する前に、上限到達の候補が無く温存中・アダプタ不可だけなら、ターンを始めずに子を全候補枯渇の
  /// 失敗で閉じて親へ報告する。
  func testDormantChildWithoutLimitCandidatesFailsWithoutTurn() throws {
    let hub = try startHubWithWorkerRole()
    defer { Support.shutdown(hub) }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude)])
    world.roleChains = ["worker": [Support.fake(.codex)]]
    world.install(on: hub)
    hub.submitHuman(try Support.toolLine("Agent", ["role": "worker", "prompt": "!say 1 回目"]))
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
}
