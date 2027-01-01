import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  private static let interrupted = "!say 途中の回答\n!prompt-error -32003 {}"

  func testAgyQuotaConfirmedDuringAFailedSwitchResumesTheTurnWithoutTheTimer() throws {
    for percent in [10, 100] {
      let log = HarnessPromptLog()
      let sent = log.texts.count
      let launch = AsyncGate()
      let (hub, world) = try startHub(
        kind: .agy, chain: [Support.fake(.agy), Support.fake(.codex)],
        launcher: { kind in
          if kind == .agy {
            return try await Support.fakeLauncher(defaultArgs: log.launchArguments)(kind)
          }
          _ = await launch.wait()
          throw HarnessAdapterError.adapterNotInstalled(kind)
        })
      defer {
        launch.release()
        Support.shutdown(hub)
      }
      let agy = HarnessAgyConnectionWorld(
        connected: try XCTUnwrap(hub.rootSession.connection?.adapterCommand), world: world)
      agy.install(on: hub)
      agy.load(10)
      var verifications = 0
      hub.agyQuotaVerifier = { _, _ in
        verifications += 1
        agy.load(100)
        return HarnessFallbackFixtures.verifiedAgyExhaustion(
          HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil))
      }
      hub.submitHuman("!say-json \"前半の回答です。\\n\"\n!say ⚠ Quota exceeded.")
      pumpMain(until: { launch.hasEntered }, "codex の起動")
      XCTAssertEqual(log.texts.count - sent, 1)
      XCTAssertEqual(verifications, 1)
      agy.load(percent)
      hub.handleFallbackPolicyChange(.usage(.agy))
      launch.release()
      pumpMain(until: { hub.rootSession.pumpTask == nil }, "切替失敗後の判定")

      let resumes = percent == 10
      XCTAssertEqual(log.texts.count - sent, resumes ? 2 : 1)
      XCTAssertEqual(Probe.isWaitingRecovery(hub), !resumes)
      XCTAssertEqual(Probe.outcomes(hub).count, resumes ? 1 : 0)
      XCTAssertEqual(world.pendingTimers.count, resumes ? 0 : 1)
      XCTAssertTrue(world.refreshRequests.isEmpty)
    }
  }

  func testEmptyPrioritiesReleaseTheWaitOnlyForTheMatchingAgyConnection() throws {
    for (matches, delivered) in [(true, false), (false, false), (true, true), (false, true)] {
      let (hub, world) = try startHub(kind: .agy, chain: [Support.fake(.agy)])
      defer { Support.shutdown(hub) }
      let agy = HarnessAgyConnectionWorld(
        connected: try XCTUnwrap(hub.rootSession.connection?.adapterCommand), world: world)
      agy.install(on: hub)
      if !delivered { agy.load(100) }
      let recovered = recoveredInputs(of: hub)
      let input = delivered ? Self.interrupted : "!say 回復後の回答"
      hub.submitHuman(input)
      pumpMain(until: { Probe.isWaitingRecovery(hub) && hub.rootSession.pumpTask == nil })
      XCTAssertEqual(Probe.deliveredCount(hub), delivered ? 1 : 0)

      world.chain = []
      if !matches { agy.changeCommand() }
      hub.handleFallbackPolicyChange(.config(.fallbackPriorities))
      pumpMain(until: { hub.rootSession.pumpTask == nil }, "優先順の変更後の判定")

      XCTAssertFalse(Probe.isWaitingRecovery(hub))
      XCTAssertTrue(world.pendingTimers.isEmpty)
      XCTAssertEqual(hub.rootSession.connection?.adapterCommand, agy.connected)
      XCTAssertEqual(Probe.deliveredCount(hub), matches || delivered ? 1 : 0)
      XCTAssertEqual(recovered.get(), matches || delivered ? [] : [input])
      XCTAssertEqual(
        hub.rootExhaustedStopBanner?.candidates.map(\.reason),
        matches ? nil : [.adapterUnavailable])
      try assertOutcome(of: hub, matches: matches, delivered: delivered)
    }
  }

  private func assertOutcome(of hub: HarnessHub, matches: Bool, delivered: Bool) throws {
    guard matches || delivered else { return XCTAssertTrue(Probe.outcomes(hub).isEmpty) }
    let outcome = try XCTUnwrap(Probe.outcomes(hub).last)
    XCTAssertEqual(Probe.outcomes(hub).count, 1)
    if matches {
      guard case .completed = outcome else { return XCTFail("\(outcome)") }
    } else {
      guard case .failed = outcome else { return XCTFail("\(outcome)") }
    }
  }

  func testAgyWithoutUsageSupportReceivesTheInputOnlyWhenItsCommandMatches() throws {
    for matches in [true, false] {
      let (hub, world) = try startHub(kind: .codex, chain: [Support.fake(.codex)])
      defer { Support.shutdown(hub) }
      world.exhaust(.codex)
      let input = "!say 切替後の回答"
      hub.submitHuman(input)
      pumpMain(until: { Probe.isWaitingRecovery(hub) && hub.rootSession.pumpTask == nil })
      let command = try Support.awaitMain { try await Support.fakeLauncher()(.agy) }
      let agy = HarnessAgyConnectionWorld(connected: command, world: world)
      agy.install(on: hub)
      if !matches { agy.changeCommand() }
      world.quotas[.agy] = .unavailable(.agy)
      let recovered = recoveredInputs(of: hub)

      world.chain = [Support.fake(.agy)]
      hub.handleFallbackPolicyChange(.config(.fallbackPriorities))
      pumpMain(until: { hub.rootSession.pumpTask == nil }, "agy への切替後の判定")

      XCTAssertEqual(hub.rootSession.connection?.adapterCommand, command)
      XCTAssertEqual(hub.rootSession.kind, .agy)
      XCTAssertEqual(Probe.deliveredCount(hub), matches ? 1 : 0)
      XCTAssertEqual(Probe.outcomes(hub).count, matches ? 1 : 0)
      XCTAssertFalse(Probe.isWaitingRecovery(hub))
      XCTAssertTrue(world.pendingTimers.isEmpty)
      XCTAssertTrue(hub.queuedHumanInputs.isEmpty)
      XCTAssertEqual(recovered.get(), matches ? [] : [input])
      XCTAssertEqual(
        hub.rootExhaustedStopBanner?.candidates.map(\.reason),
        matches ? nil : [.adapterUnavailable])
    }
  }

  func testAgyQuotaOfTheCurrentCommandHandsOffBeforeTheTurn() throws {
    for percent in [10, 100] {
      let (hub, world) = try startHub(
        kind: .agy, chain: [Support.fake(.agy), Support.fake(.codex)])
      defer { Support.shutdown(hub) }
      let agy = HarnessAgyConnectionWorld(
        connected: try XCTUnwrap(hub.rootSession.connection?.adapterCommand), world: world)
      agy.install(on: hub)
      hub.submitHuman("!say 準備")
      Support.waitForOutcomes(in: hub, atLeast: 1)
      agy.changeCommand()
      agy.load(percent)

      hub.submitHuman("!say 回答")
      Support.waitForOutcomes(in: hub, atLeast: 2)

      let handsOff = percent == 100
      XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), handsOff ? [.codex] : [])
      XCTAssertEqual(hub.rootSession.kind, handsOff ? .codex : .agy)
      XCTAssertEqual(Probe.deliveredCount(hub), 2)
      if handsOff { try assertHandoffBeforeLastDelivery(in: hub) }
      guard case .completed = Probe.outcomes(hub).last else {
        return XCTFail("\(percent) \(Probe.outcomes(hub))")
      }
    }
  }

  func testUndeliveredInputWaitsOnlyForCandidatesOtherThanTheOutdatedAgyConnection() throws {
    for otherCanRecover in [false, true] {
      let codex = otherCanRecover ? [Support.fake(.codex)] : []
      let (hub, world) = try startHub(kind: .agy, chain: [Support.fake(.agy)] + codex)
      defer { Support.shutdown(hub) }
      let agy = HarnessAgyConnectionWorld(
        connected: try XCTUnwrap(hub.rootSession.connection?.adapterCommand), world: world)
      agy.install(on: hub)
      agy.changeCommand()
      agy.load(100)
      world.exhaust(.codex, resetsIn: nil)
      let recovered = recoveredInputs(of: hub)
      let input = "!say 回答"
      hub.submitHuman(input)
      pumpMain(until: { !Probe.exhaustedLogs(hub).isEmpty && hub.rootSession.pumpTask == nil })

      let reasons: [HarnessFallbackExhaustedCandidateReason] =
        [.adapterUnavailable]
        + (otherCanRecover ? [.quotaExhausted(poolLabel: "5h", resetAtMs: nil)] : [])
      let logs = Probe.exhaustedLogs(hub)
      XCTAssertEqual(logs.map(\.mode), [otherCanRecover ? .waitingRecovery : .stopped])
      XCTAssertEqual(logs.first?.detail.candidates.map(\.reason), reasons)
      XCTAssertEqual(Probe.isWaitingRecovery(hub), otherCanRecover)
      XCTAssertEqual(world.timers.count, otherCanRecover ? 1 : 0)
      XCTAssertEqual(Probe.deliveredCount(hub), 0)
      XCTAssertEqual(recovered.get(), otherCanRecover ? [] : [input])
      XCTAssertEqual(
        hub.rootExhaustedStopBanner?.candidates.map(\.reason), otherCanRecover ? nil : reasons)
    }
  }

  func testPATHChangeKeepsTheRecoveryOnlyWhenTheExecutableIsAlreadyResolved() throws {
    for resolvesByPATH in [false, true] {
      let (hub, world) = try startHub(
        kind: .agy, chain: [Support.fake(.agy)],
        launcher: { kind in
          let command = try await Support.fakeLauncher()(kind)
          return HarnessAdapterCommand(
            executable: command.executable, arguments: command.arguments,
            environment: command.environment, resolvesExecutableByPATH: resolvesByPATH,
            agyLaunch: command.agyLaunch)
        })
      defer { Support.shutdown(hub) }
      let agy = HarnessAgyConnectionWorld(
        connected: try XCTUnwrap(hub.rootSession.connection?.adapterCommand), world: world)
      agy.install(on: hub)
      agy.changePATH()
      agy.load(100)
      let recovered = recoveredInputs(of: hub)
      let input = "!say 回復後の回答"
      hub.submitHuman(input)
      pumpMain(until: { !Probe.exhaustedLogs(hub).isEmpty && hub.rootSession.pumpTask == nil })
      XCTAssertEqual(Probe.isWaitingRecovery(hub), !resolvesByPATH)
      XCTAssertEqual(recovered.get(), resolvesByPATH ? [input] : [])
      guard !resolvesByPATH else { continue }

      agy.load(10)
      world.fireLatestTimer()
      Support.waitForOutcomes(in: hub, atLeast: 1)
      XCTAssertFalse(Probe.isWaitingRecovery(hub))
      XCTAssertEqual(Probe.deliveredCount(hub), 1)
      XCTAssertEqual(hub.rootSession.connection?.adapterCommand, agy.connected)
    }
  }

  func recoveredInputs(of hub: HarnessHub) -> LockedBox<[String]> {
    let recovered = LockedBox<[String]>([])
    hub.addObserver { event in
      guard case .recoveredInput(let items) = event else { return }
      recovered.mutate { $0 += items.map(\.shown) }
    }
    return recovered
  }
}
