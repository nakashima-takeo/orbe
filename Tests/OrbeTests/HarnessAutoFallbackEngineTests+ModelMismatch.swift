import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  private var sonnet: HarnessFallbackCandidate { Support.fake(.claude, "claude-sonnet-4-6") }
  private var haiku: HarnessFallbackCandidate { Support.fake(.claude, "claude-haiku-4-5") }
  private var modelRequestLog: URL { TestScratch.caseDir.appendingPathComponent("model-requests") }

  func requestedModels() throws -> [String] {
    try String(contentsOf: modelRequestLog, encoding: .utf8).split(separator: "\n").map(String.init)
  }

  func startClaudeModelSwitch(
    behavior: String, chain: [HarnessFallbackCandidate]
  ) throws -> (HarnessHub, HarnessFallbackWorld) {
    let requests = modelRequestLog
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .claude, model: "default",
          launcher: { kind in
            guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
            return HarnessAdapterCommand(
              executable: script,
              arguments: ["Opus 4.6", reset, "100", "", behavior, "", requests.path])
          }))
    }
    let world = HarnessFallbackWorld(chain: chain)
    world.modelHints = HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6")
    world.install(on: hub)
    return (hub, world)
  }

  func testMidTurnMismatchVerifiesNextModelBeforeContinuing() throws {
    try assertNextModelVerified(.midTurn)
  }

  func testPreTurnMismatchVerifiesNextModelBeforeDelivery() throws {
    try assertNextModelVerified(.preTurn)
  }

  func testRecoveryMismatchVerifiesNextModelBeforeResuming() throws {
    try assertNextModelVerified(.recovery)
  }

  private enum SwitchPhase {
    case midTurn
    case preTurn
    case recovery
  }

  private func assertNextModelVerified(_ phase: SwitchPhase) throws {
    let (hub, world) = try startClaudeModelSwitch(
      behavior: phase == .preTurn ? "next-model" : "quota-next-model",
      chain: [sonnet, haiku, Support.fake(.codex, "m1")])
    defer { Support.shutdown(hub) }
    if phase == .preTurn {
      world.reserved = [.init(kind: .claude, poolId: "seven_day_opus")]
    } else if phase == .recovery {
      world.exhaust(.codex)
      hub.onUsageSignal = { signal in
        if case .quotaExceeded = signal { world.exhaust(.claude) }
      }
    }
    hub.submitHuman("モデル切替の確認")
    if phase == .recovery {
      pumpMain(until: { Probe.isWaitingRecovery(hub) }, "配信済みターンの回復待ち")
      XCTAssertNotNil(hub.rootSession.recoveryWait?.inProgressTurn)
      world.recover(.claude)
      hub.handleFallbackPolicyChange(.usage(.claude))
    }
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "切替後のターン完了")
    XCTAssertEqual(try requestedModels(), [sonnet.model, haiku.model])
    XCTAssertEqual(Probe.modelSwitches(hub).map(\.requested), [haiku.model])
    XCTAssertEqual(Probe.modelSwitches(hub).map(\.current), [haiku.model])
    XCTAssertEqual(hub.rootSession.currentModel, haiku.model)
    XCTAssertTrue(Probe.handoffs(hub).isEmpty)
    XCTAssertEqual(Probe.deliveredCount(hub), 1)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty)
    guard case .completed = Probe.outcomes(hub).last else { return XCTFail("ターンが未完了") }
  }

  func testPreTurnMismatchSkipsUnlistedNextModel() throws {
    let (hub, world) = try startClaudeModelSwitch(
      behavior: "unexpected-model", chain: [sonnet, haiku, Support.fake(.codex)])
    defer { Support.shutdown(hub) }
    hub.submitHuman("初回")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    world.reserved = [.init(kind: .claude, poolId: "seven_day_opus")]
    hub.submitHuman("!say 引き継ぎ")
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "選択肢にないモデルの除外")
    XCTAssertEqual(try requestedModels(), [sonnet.model])
    XCTAssertTrue(Probe.modelSwitches(hub).isEmpty)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex])
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertEqual(Probe.deliveredCount(hub), 2)
    guard case .completed = Probe.outcomes(hub).last else { return XCTFail("引き継ぎ後のターンが未完了") }
  }

  func testTwoMismatchesCannotRestoreOriginalOveragePermission() throws {
    let (hub, world) = try startClaudeModelSwitch(
      behavior: "return-default", chain: [sonnet, haiku])
    defer { Support.shutdown(hub) }
    world.overagePolicy = .afterPlan
    world.quotas[.claude] = HarnessFallbackFixtures.quota(
      .claude, pools: [HarnessFallbackFixtures.pool("seven_day_opus", weekly: 100)],
      overage: HarnessFallbackFixtures.overage(.claude, availability: .available))
    hub.submitHuman("未配信の入力")
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "連続するモデル不一致の判定")
    XCTAssertEqual(try requestedModels(), [sonnet.model, haiku.model])
    XCTAssertEqual(hub.rootSession.currentModel, "default")
    XCTAssertEqual(Probe.deliveredCount(hub), 0)
    XCTAssertTrue(Probe.modelSwitches(hub).isEmpty)
    XCTAssertEqual(
      hub.rootExhaustedStopBanner?.candidates.map(\.reason),
      Array(repeating: .switchFailed(detail: HarnessMessages.requiredModelMismatch), count: 2))
  }
}
