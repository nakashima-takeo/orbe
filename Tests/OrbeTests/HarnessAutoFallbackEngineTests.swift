import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 途中・次ターン前の自動引き継ぎ（同一 CLI はモデル切替、別 CLI はセッション内ハンドオフ）と、1 論理ターンで
/// 優先順を最大 1 周に抑える契約を守る。
///
/// 壊れると何が起きるか: 上限に達したターンがそのまま失敗して作業が止まる、引き継いだ先で利用者の入力が二重に
/// 配信される、使えない候補の間で切替を繰り返して止まらない、上限到達の CLI へ次のターンを送って即座に失敗する。
@MainActor
final class HarnessAutoFallbackEngineTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport
  typealias Probe = HarnessAutoFallbackProbe

  func startHub(
    kind: HarnessAgentKind = .claude,
    chain: [HarnessFallbackCandidate],
    launcher: HarnessAdapterLauncher? = nil,
    store: HarnessConversationStore? = nil
  ) throws -> (HarnessHub, HarnessFallbackWorld) {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: kind, model: "fake-small", launcher: launcher, store: store))
    }
    let world = HarnessFallbackWorld(chain: chain)
    world.install(on: hub)
    return (hub, world)
  }

  /// 進捗のあるターンが上限に達したら、同じ CLI の次の候補へモデルを切り替え、続行指示で同じ論理ターンを続ける。
  /// 配信は 1 回だけで、切替ログに契機を残す。
  func testMidTurnQuotaExceededSwitchesModelAndContinuesSameLogicalTurn() throws {
    let (hub, _) = try startHub(chain: [Support.fake(.claude), Support.fake(.claude, "fake-large")])
    defer { Support.shutdown(hub) }

    hub.submitHuman("!say 前半\n!prompt-error -32003 {}")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    let switches = Probe.modelSwitches(hub)
    XCTAssertEqual(switches.map(\.current), ["fake-large"])
    XCTAssertEqual(switches.first?.trigger, .quotaExhausted)
    XCTAssertEqual(Probe.deliveredCount(hub), 1, "同じ論理ターンを続け、配信を重ねない")
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("続行したターンは完了する: \(Probe.outcomes(hub))")
    }
    XCTAssertEqual(hub.rootSession.currentModel, "fake-large")
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("前半"))
  }

  /// 進捗のないまま上限に達したら別 CLI へ引き継ぎ、元の入力をそのまま送り直す。境界ログに契機を残し、
  /// 配信は 1 回だけ。
  func testMidTurnQuotaExceededWithoutProgressHandsOffAndResendsOriginalPrompt() throws {
    let (hub, _) = try startHub(chain: [Support.fake(.claude), Support.fake(.codex)])
    defer { Support.shutdown(hub) }

    hub.submitHuman("!say 準備\n")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    hub.submitHuman("!prompt-error-on claude/fake-small -32003 {}\n!say 引き継ぎ後")
    Support.waitForOutcomes(in: hub, atLeast: 2)

    let handoffs = Probe.handoffs(hub)
    XCTAssertEqual(handoffs.map(\.toKind), [.codex])
    XCTAssertEqual(handoffs.first?.trigger, .quotaExhausted)
    XCTAssertEqual(handoffs.first?.candidateRank, 2)
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertEqual(Probe.deliveredCount(hub), 2, "引き継ぎで入力を重ねて配信しない")
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("引き継いだターンは完了する: \(Probe.outcomes(hub))")
    }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("引き継ぎ後"))
  }

  /// 1 論理ターンで優先順を 1 周したら、それ以上は切り替えずに回復待ちへ移る（配信済みのターンは結果を記録しない）。
  /// 中断すると回復待ちと予約した再確認を解く。
  func testCycleIsBoundedToOneRoundAndInterruptReleasesRecoveryWait() throws {
    let (hub, world) = try startHub(
      chain: [Support.fake(.claude), Support.fake(.claude, "fake-large")])
    defer { Support.shutdown(hub) }

    hub.submitHuman("!prompt-error -32003 {}")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")

    XCTAssertEqual(Probe.modelSwitches(hub).count, 1, "優先順は 1 周まで")
    XCTAssertEqual(Probe.exhaustedLogs(hub).map(\.mode), [.waitingRecovery])
    XCTAssertEqual(
      Probe.exhaustedLogs(hub).first?.detail.candidates.map(\.reason),
      [
        .quotaExhausted(poolLabel: nil, resetAtMs: nil),
        .quotaExhausted(poolLabel: nil, resetAtMs: nil),
      ])
    XCTAssertTrue(Probe.outcomes(hub).isEmpty, "回復待ちのターンは結果を記録しない")
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.state, .waitingRecovery)
    XCTAssertEqual(
      world.pendingTimers.map(\.fireAt), [world.now.addingTimeInterval(300)],
      "解除時刻が分からなければ 5 分後に再確認する")

    _ = hub.interrupt()
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty, "予約した再確認を取り消す")
    guard case .cancelled(cause: .interrupt, _) = Probe.entries(hub).last else {
      return XCTFail("中断を記録する: \(String(describing: Probe.entries(hub).last))")
    }
  }

  /// 次のターンの前に現在の CLI が上限に達していれば、配信より先に別 CLI へ引き継ぐ。
  func testPreTurnExhaustionHandsOffBeforeDelivering() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude), Support.fake(.codex)])
    defer { Support.shutdown(hub) }

    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    world.exhaust(.claude)
    hub.submitHuman("!say 2 回目")
    Support.waitForOutcomes(in: hub, atLeast: 2)

    let entries = Probe.entries(hub)
    let handoffIndex = try XCTUnwrap(
      entries.firstIndex {
        if case .parentHandoff = $0 { return true }
        return false
      })
    let secondDelivery = try XCTUnwrap(
      entries.lastIndex {
        if case .delivered = $0 { return true }
        return false
      })
    XCTAssertLessThan(handoffIndex, secondDelivery, "配信より先に引き継ぐ")
    XCTAssertEqual(Probe.handoffs(hub).first?.trigger, .quotaExhausted)
    XCTAssertEqual(Probe.handoffs(hub).first?.reasonPoolLabel, "5h")
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertEqual(Probe.deliveredCount(hub), 2)
  }

  /// 次のターンの前に、全候補が温存中またはアダプタ不可なら回復を待たずに止める。利用者の入力はコンポーザーへ
  /// 戻し、停止の通知を立てる。CLI へは何も配信しない。
  func testPreTurnExhaustionWithoutLimitStopsAndReturnsInput() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude), Support.fake(.codex)])
    defer { Support.shutdown(hub) }
    var recovered: [HarnessDelivery] = []
    _ = hub.addObserver { event in
      if case .recoveredInput(let items) = event { recovered += items }
    }

    world.availableAdapters = []
    hub.submitHuman("!say 送れない入力")
    pumpMain(until: { hub.rootExhaustedStopBanner != nil }, timeout: Support.timeout, "即停止")

    XCTAssertEqual(Probe.exhaustedLogs(hub).map(\.mode), [.stopped])
    XCTAssertEqual(
      Probe.exhaustedLogs(hub).first?.detail.candidates.map(\.reason),
      [.adapterUnavailable, .adapterUnavailable])
    XCTAssertEqual(recovered.map(\.shown), ["!say 送れない入力"])
    XCTAssertEqual(Probe.deliveredCount(hub), 0)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.timers.isEmpty, "回復を待たないので再確認を予約しない")

    world.availableAdapters = nil
    hub.handleFallbackPolicyChange(.settings)
    XCTAssertNil(hub.rootExhaustedStopBanner, "候補が使えるようになれば停止の通知を下ろす")
  }
}
