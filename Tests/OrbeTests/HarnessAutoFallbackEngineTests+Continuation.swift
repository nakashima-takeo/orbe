import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testMidTurnHandoffWithProgressAttachesOriginalRequest() throws {
    let (hub, _) = try startHub(chain: [Support.fake(.claude), Support.fake(.codex)])
    defer { Support.shutdown(hub) }

    hub.submitHuman("!say 前半\n!prompt-error-on claude/fake-small -32003 {}\n!echo")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex])
    XCTAssertTrue(Probe.modelSwitches(hub).isEmpty, "別 CLI への引き継ぎをモデル切替として扱わない")
    XCTAssertEqual(Probe.deliveredCount(hub), 1, "同じ論理ターンを続け、配信を重ねない")
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("続行したターンは完了する: \(Probe.outcomes(hub))")
    }
    let echoed = Support.messages(in: hub, sessionId: "s1")
    XCTAssertTrue(echoed.contains("別の CLI へ引き継ぎました"))
    XCTAssertTrue(echoed.contains("中断した作業の元の依頼は次のとおりです。\n\n!say 前半"))
  }

  func testHandoffResendsSlashInputInTheFormOfTheNewCLI() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    store.updateCLICommands(
      [.init(name: "$deploy", description: "")], kind: .codex, cwd: TestScratch.caseDir.path)
    let log = HarnessPromptLog()
    let (hub, _) = try startHub(
      chain: [Support.fake(.claude), Support.fake(.codex)],
      launcher: Support.fakeLauncher(defaultArgs: log.launchArguments), store: store)
    defer { Support.shutdown(hub) }

    hub.submitHuman("/deploy\n!prompt-error-on claude/fake-small -32003 {}")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertEqual(
      log.texts.compactMap { $0.components(separatedBy: "\n").first }, ["/deploy", "$deploy"])
  }

  func testInterruptedPreTurnHandoffDoesNotSkipCandidateOnNextInput() throws {
    let holdsCodex = LockedBox(true)
    let launcher: HarnessAdapterLauncher = { kind in
      HarnessAdapterCommand(
        executable: HarnessTestSupport.fakeACPPath,
        arguments: ["--cli-style", kind.rawValue]
          + (kind == .codex && holdsCodex.get() ? ["--no-connect"] : []),
        environment: ["PATH": "/usr/bin:/bin"])
    }
    let (hub, world) = try startHub(
      chain: [Support.fake(.claude), Support.fake(.codex)], launcher: launcher)
    defer { Support.shutdown(hub) }
    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    world.exhaust(.claude)
    hub.submitHuman("!say 中断される入力")
    pumpMain(
      until: { hub.isParentHandoffInProgress }, timeout: Support.timeout, "引き継ぎ先の接続待ち")
    _ = hub.interrupt()
    pumpMain(
      until: { !hub.isParentHandoffInProgress }, timeout: Support.timeout, "引き継ぎの打ち切り")
    XCTAssertTrue(Probe.handoffs(hub).isEmpty)

    holdsCodex.set(false)
    hub.submitHuman("!say 再送")
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex], "中断した候補を飛ばさない")
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("引き継いだターンは完了する: \(Probe.outcomes(hub))")
    }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("再送"))
  }

  func testChildMidTurnHandoffCompletesSameLogicalTurnAndReports() throws {
    let hub = try startHubWithWorkerRole(model: "fake-large")
    defer { Support.shutdown(hub) }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude, "fake-large")])
    world.roleChains = ["worker": [Support.fake(.claude), Support.fake(.codex)]]
    world.install(on: hub)

    hub.submitHuman(
      try Support.toolLine(
        "Agent",
        [
          "role": "worker",
          "prompt": "!say 子の前半\n!prompt-error-on claude/fake-small -32003 {}\n!echo",
        ]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s2") >= 1
          && Support.outcomeCount(in: hub, sessionId: "s1") >= 2
      },
      timeout: Support.timeout, "子の完了と親への報告")

    XCTAssertEqual(Probe.handoffs(hub, "s2").map(\.toKind), [.codex])
    XCTAssertEqual(Probe.handoffs(hub, "s2").first?.trigger, .quotaExhausted)
    XCTAssertEqual(Probe.deliveredCount(hub, "s2"), 1, "子も同じ論理ターンを続け、配信を重ねない")
    guard case .completed = Probe.outcomes(hub, "s2").last else {
      return XCTFail("子の続行したターンは完了する: \(Probe.outcomes(hub, "s2"))")
    }
    XCTAssertTrue(
      Support.messages(in: hub, sessionId: "s2").contains("中断した作業の元の依頼は次のとおりです。"))
    XCTAssertTrue(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.contains {
        $0.kind == .childDone
      }, "親へ完了を報告する")
  }

  func testDormantChildSwitchesModelBeforeResume() throws {
    let hub = try startHubWithWorkerRole()
    defer { Support.shutdown(hub) }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude)])
    world.roleChains = ["worker": [Support.fake(.codex), Support.fake(.codex, "fake-large")]]
    world.install(on: hub)
    hub.submitHuman(try Support.toolLine("Agent", ["role": "worker", "prompt": "!say 1 回目"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
      },
      timeout: Support.timeout, "子の休止")

    world.quotas[.codex] = HarnessFallbackFixtures.quota(
      .codex,
      pools: [
        HarnessFallbackFixtures.pool("fake-small", fiveHour: 100),
        HarnessFallbackFixtures.pool(HarnessQuotaPool.codexBasePoolId, fiveHour: 10),
      ])
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say 再開後"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s2") >= 2
          && Support.outcomeCount(in: hub, sessionId: "s1") >= 4
      },
      timeout: Support.timeout, "再開した子の完了と親への報告")

    XCTAssertEqual(Probe.modelSwitches(hub, "s2").map(\.current), ["fake-large"])
    XCTAssertEqual(Probe.modelSwitches(hub, "s2").first?.trigger, .quotaExhausted)
    XCTAssertTrue(Probe.handoffs(hub, "s2").isEmpty, "同じ CLI のまま再開する")
    guard case .completed = Probe.outcomes(hub, "s2").last else {
      return XCTFail("再開した子のターンは完了する: \(Probe.outcomes(hub, "s2"))")
    }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s2").contains("再開後"))
  }

  func testPendingTurnContinuationPreservesWorkingInvariantsAndInterruptClearsIt() throws {
    let (hub, _) = try startHub(chain: [Support.fake(.claude), Support.fake(.codex)])
    defer { Support.shutdown(hub) }

    let root = hub.rootSession
    XCTAssertEqual(root.state(hasPermission: false), .idle)
    XCTAssertFalse(hub.hasRunningTurn)

    let budget = makeContinuationBudget()
    root.pendingTurnContinuation = (budget, .recovered)

    XCTAssertTrue(root.hasPendingTurnContinuation)
    XCTAssertEqual(root.state(hasPermission: false), .working)
    XCTAssertTrue(root.hasContinuousActivity)
    XCTAssertTrue(hub.hasRunningTurn)
    XCTAssertEqual(hub.modelSwitchBlocker, .turnActive)
    XCTAssertEqual(hub.parentHandoffBlocker, .turnActive)

    let switchResult = try Support.awaitMain { await hub.setModel("fake-large", origin: .manual) }
    guard case .rejected = switchResult else {
      return XCTFail("継続ターン待ち中は setModel 実呼び出しを拒否する: \(switchResult)")
    }

    hub.submitHuman("保留指示")
    XCTAssertEqual(hub.queuedHumanInputs, ["保留指示"], "継続ターン待ち中の利用者入力は予約入力へ入る")

    let recovered = hub.interrupt()
    XCTAssertEqual(recovered.map(\.shown), ["保留指示"])
    XCTAssertNil(root.pendingTurnContinuation, "中断で継続ターン待ちを確実に回収・クリアする")
    XCTAssertFalse(root.hasPendingTurnContinuation)
    XCTAssertFalse(hub.hasRunningTurn)
    XCTAssertTrue(
      root.transcript.committed.contains {
        if case .cancelled(cause: .interrupt, _) = $0 { return true }
        return false
      }, "配信済み未完ターンの中断記録が残る")

    root.pendingTurnContinuation = (budget, .recovered)
    root.markStopped()
    XCTAssertFalse(root.hasPendingTurnContinuation)
    XCTAssertNotEqual(root.state(hasPermission: false), .working)
  }

  func testPendingTurnContinuationInChildBlocksDeadlockAndClearsOnQuiesceAndShutdown() throws {
    let hub = try startHubWithWorkerRole()
    defer { Support.shutdown(hub) }

    let askGrand = try Support.toolLine("AskParent", ["question": "孫確認"])
    let spawnGrand = try Support.toolLine("Agent", ["role": "worker", "prompt": askGrand])
    hub.submitHuman(try Support.toolLine("Agent", ["role": "worker", "prompt": spawnGrand]))
    pumpMain(
      until: {
        hub.sessionSnapshot(id: "s2")?.state == .waitingChild
          && hub.sessionSnapshot(id: "s3")?.state == .waitingParent
          && !hub.hasRunningTurn
      },
      timeout: Support.timeout, "子 s2（子待ち）・孫 s3（親待ち）が接続済みのまま静止する")

    let child = try XCTUnwrap(hub.sessionById["s2"])
    let grand = try XCTUnwrap(hub.sessionById["s3"])
    XCTAssertEqual(hub.deadlockedChildIds, ["s3"], "前提: 継続ターン待ちが無ければ親待ち孫 s3 が膠着対象")

    let budget = makeContinuationBudget()
    child.pendingTurnContinuation = (budget, .recovered)
    XCTAssertTrue(child.hasPendingTurnContinuation)
    XCTAssertTrue(hub.hasRunningTurn, "子の継続ターン待ちでも hub.hasRunningTurn が立つ")
    XCTAssertTrue(hub.deadlockedChildIds.isEmpty, "継続ターン待ち中は親待ち子を膠着へ誤判定しない")

    _ = grand.closeWaits()
    XCTAssertTrue(grand.waits.isEmpty, "前提: 孫の待ちが空の状態で継続ターン中断記録を検証する")
    grand.pendingTurnContinuation = (budget, .recovered)
    hub.quiesceSubtree(root: child)
    XCTAssertNil(child.pendingTurnContinuation, "quiesceSubtree で対象自身の継続ターン待ちをクリアする")
    XCTAssertNil(grand.pendingTurnContinuation, "quiesceSubtree で配下子孫の継続ターン待ちをクリアする")
    XCTAssertTrue(
      grand.transcript.committed.contains {
        if case .cancelled(cause: .interrupt, waits: let waits) = $0 { return waits.isEmpty }
        return false
      }, "配下子孫の未完継続ターンへ waits 空の中断記録が残る")

    _ = hub.rootSession.closeWaits()
    XCTAssertTrue(hub.rootSession.waits.isEmpty, "前提: 親の待ちが空の状態で継続ターン終了記録を検証する")
    hub.rootSession.pendingTurnContinuation = (budget, .recovered)
    hub.prepareShutdown()
    XCTAssertNil(hub.rootSession.pendingTurnContinuation, "prepareShutdown で継続ターン待ちを回収・クリアする")
    XCTAssertTrue(
      hub.rootSession.transcript.committed.contains {
        if case .cancelled(cause: .exit, waits: let waits) = $0 { return waits.isEmpty }
        return false
      }, "prepareShutdown で配信済み未完ターンの waits 空終了記録が残る")
  }

  func testPendingTurnContinuationClearsOnConnectionReleaseAndAllowsSubsequentResume() throws {
    let hub = try startHubWithWorkerRole()
    defer { Support.shutdown(hub) }

    let askChild = try Support.toolLine("AskParent", ["question": "確認"])
    hub.submitHuman(try Support.toolLine("Agent", ["role": "worker", "prompt": askChild]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.sessionSnapshot(id: "s2")?.state == .waitingParent
      },
      timeout: Support.timeout, "子 s2 が接続済みの親待ちへ入る")

    let child = try XCTUnwrap(hub.sessionById["s2"])
    child.pendingTurnContinuation = (makeContinuationBudget(), .recovered)
    XCTAssertTrue(child.hasPendingTurnContinuation)

    try Support.awaitMain { await child.releaseConnection(exited: true) }

    XCTAssertNil(child.pendingTurnContinuation, "接続解放で継続ターン待ちが残留しない")
    XCTAssertFalse(child.hasPendingTurnContinuation)
    XCTAssertEqual(child.process, .none)
    XCTAssertTrue(
      child.transcript.committed.contains {
        if case .outcome(.failed(reason: let reason, _, _)) = $0 {
          return reason == HarnessMessages.turnConnectionLostError
        }
        return false
      }, "未完の継続ターンが接続喪失の失敗として記録される")
    pumpMain(
      until: {
        Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.contains {
          $0.kind == .childFailed
        }
      },
      timeout: Support.timeout, "子の継続ターン失敗が親へ報告される")

    let outcomesBefore = Support.outcomeCount(in: hub, sessionId: "s2")
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say 復帰完了"]))
    pumpMain(
      until: { Support.outcomeCount(in: hub, sessionId: "s2") > outcomesBefore },
      timeout: Support.timeout, "継続ターン解放後に同じ子を再開して完了できる")
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s2").contains("復帰完了"))
  }

  func makeContinuationBudget() -> ActiveTurnBudget {
    ActiveTurnBudget(
      originalDeliveries: [
        HarnessDelivery(kind: .human, summary: "元の依頼", shown: "元の依頼", text: "元の依頼")
      ],
      turnStartCommittedCount: 0,
      startedAt: Date(),
      startedUptime: 0,
      hasProgress: false)
  }

  func startHubWithWorkerRole(model: String = "fake-small") throws -> HarnessHub {
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(identity: .init(name: "worker", source: .user)))
    return try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, model: model, contextProvider: provider))
    }
  }
}
