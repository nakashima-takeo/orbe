import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 別 CLI への自動引き継ぎで同じ論理ターンを続ける契約（元の依頼の本文を添えること・親と子で同じであること・
/// 中断した引き継ぎの試行記録を残さないこと・休止中の子の再開前の切替）を守る。
///
/// 壊れると何が起きるか: 引き継いだ先の CLI が何を続ければよいか分からず作業が止まる、子が上限に達すると親の
/// 子待ちが解けない、中断した引き継ぎの候補を次のターンで飛ばして回復待ちに入る、休止中の子が上限の
/// モデルで再開して即座に失敗する。
extension HarnessAutoFallbackEngineTests {
  /// 進捗のあるターンが上限に達して別 CLI へ引き継いだら、続行指示に元の依頼の本文を添えて同じ論理ターンを続ける。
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

  /// ターン開始前の引き継ぎを中断しても試行記録を残さず、次の入力では同じ候補へ引き継ぎ直す。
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

  /// 子の進捗のあるターンが上限に達したら、役割の優先順の次の CLI へ引き継いで同じ論理ターンを完了し、親へ報告する。
  func testChildMidTurnHandoffCompletesSameLogicalTurnAndReports() throws {
    // 子の報告本文に上限到達の指示行が入るので、親は別のモデルで動かす（親が同じ行で上限に達しないように）。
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

  /// 休止中の子は、再開の前に現在のモデルが上限に達していれば、同じ CLI の次の候補のモデルで再開する。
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

  /// 回復待ちから配信済みターンへ再開する直前（`pendingTurnContinuation != nil`）でも稼働状態・
  /// 連続稼働・切替ブロッカー・中断回収が一貫して保たれ、中断で継続ターンが孤児化しないことを守る。
  func testPendingTurnContinuationPreservesWorkingInvariantsAndInterruptClearsIt() throws {
    let (hub, _) = try startHub(chain: [Support.fake(.claude), Support.fake(.codex)])
    defer { Support.shutdown(hub) }

    let root = hub.rootSession
    XCTAssertEqual(root.state(hasPermission: false), .idle)
    XCTAssertFalse(hub.hasRunningTurn)

    let budget = ActiveTurnBudget(
      originalDeliveries: [
        HarnessDelivery(kind: .human, summary: "元の依頼", shown: "元の依頼", text: "元の依頼")
      ],
      turnStartCommittedCount: 0,
      startedAt: Date(),
      startedUptime: 0,
      hasProgress: false)
    root.pendingTurnContinuation = (budget, "続行プロンプト")

    XCTAssertTrue(root.hasPendingTurnContinuation)
    XCTAssertEqual(root.state(hasPermission: false), .working)
    XCTAssertTrue(root.hasContinuousActivity)
    XCTAssertTrue(hub.hasRunningTurn)
    XCTAssertEqual(hub.modelSwitchBlocker, .turnActive)
    XCTAssertEqual(hub.parentHandoffBlocker, .turnActive)

    _ = hub.interrupt()

    XCTAssertNil(root.pendingTurnContinuation, "中断で継続ターン待ちを確実に回収・クリアする")
    XCTAssertFalse(root.hasPendingTurnContinuation)
    XCTAssertFalse(hub.hasRunningTurn)
    XCTAssertTrue(
      root.transcript.committed.contains {
        if case .cancelled(cause: .interrupt, _) = $0 { return true }
        return false
      }, "配信済み未完ターンの中断記録が残る")
  }

  func startHubWithWorkerRole(model: String = "fake-small") throws -> HarnessHub {
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(identity: .init(name: "worker", source: .user), allowedRoles: ["worker"]))
    return try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, model: model, contextProvider: provider))
    }
  }
}
