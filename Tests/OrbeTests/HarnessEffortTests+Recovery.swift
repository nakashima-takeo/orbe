import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEffortTests {
  private typealias Probe = HarnessAutoFallbackProbe

  private enum Change: CaseIterable {
    case none
    case exhausted
    case command
  }

  func testAgyIsCheckedAgainAfterTheEffortIsSentDuringRecovery() throws {
    for delivered in [false, true] {
      for change in Change.allCases {
        requests.clear()
        let gate = TestScratch.caseDir.appendingPathComponent("effort-\(delivered)-\(change).gate")
        let launch = launcher(["--effort-gate", gate.path])
        let command = try Support.awaitMain { try await launch(.agy) }
        let hub = try openConversation(.agy, launcher: launch)
        let world = HarnessFallbackWorld(chain: [Support.fake(.agy)])
        world.install(on: hub)
        let agy = HarnessAgyConnectionWorld(
          connected: command, world: world)
        agy.install(on: hub)
        agy.load(delivered ? 10 : 100)
        hub.submitHuman(delivered ? "!say 途中\n!prompt-error -32003 {}" : "!say 回復後の回答")
        pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })
        try select("low", in: hub)
        agy.load(10)
        world.fireLatestTimer()
        pumpMain(until: { self.sentEfforts() == ["low"] }, "effort の送信")

        switch change {
        case .none: break
        case .exhausted: agy.load(100)
        case .command: agy.changeCommand()
        }
        try Data().write(to: gate)
        pumpMain(
          until: {
            !Probe.outcomes(hub).isEmpty || !world.pendingTimers.isEmpty
              || hub.rootExhaustedStopBanner != nil
          }, "effort の応答後の判定")

        let resumes = change == .none
        let prompts = requests.sent.filter { $0 == "session/prompt" }.count
        XCTAssertEqual(prompts, (delivered ? 1 : 0) + (resumes ? 1 : 0), "\(delivered) \(change)")
        let waits = change == .exhausted
        XCTAssertEqual(
          Probe.exhaustedLogs(hub).map(\.mode),
          delivered || change != .command ? [.waitingRecovery] : [.waitingRecovery, .stopped])
        XCTAssertEqual(Probe.isWaitingRecovery(hub), waits, "\(delivered) \(change)")
        let settles = resumes || (delivered && change == .command)
        XCTAssertEqual(Probe.outcomes(hub).count, settles ? 1 : 0, "\(delivered) \(change)")
        XCTAssertEqual(world.pendingTimers.count, waits ? 1 : 0, "\(delivered) \(change)")
      }
    }
  }

  func testRecoveredInputIsMatchedAgainAfterSwitchingToAnotherCLI() throws {
    for changesCommand in [false, true] {
      requests.clear()
      let gate = TestScratch.caseDir.appendingPathComponent("effort-\(changesCommand).gate")
      let switching = AsyncGate()
      let log = HarnessPromptLog()
      let sent = log.texts.count
      let launch = launcher(["--effort-gate", gate.path])
      let agyLaunch = launcher(["--effort-gate", gate.path] + log.launchArguments)
      let command = try Support.awaitMain { try await agyLaunch(.agy) }
      let hub = try openConversation(
        .codex,
        launcher: { kind in
          if kind == .agy {
            _ = await switching.wait()
            return command
          }
          return try await launch(kind)
        })
      defer { switching.release() }
      let world = HarnessFallbackWorld(chain: [Support.fake(.codex), Support.fake(.agy)])
      world.install(on: hub)
      let agy = HarnessAgyConnectionWorld(connected: command, world: world)
      agy.install(on: hub)
      hub.submitHuman("!say 準備")
      Support.waitForOutcomes(in: hub, atLeast: 1)
      let delivered = Probe.deliveredCount(hub)
      agy.load(100)
      world.exhaust(.codex)
      let input = "!say 回復後の回答"
      hub.submitHuman(input)
      pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })
      try select("low", in: hub)
      world.recover(.codex)
      world.fireLatestTimer()
      pumpMain(until: { self.sentEfforts() == ["low"] }, "effort の送信")

      world.exhaust(.codex)
      agy.load(10)
      try Data().write(to: gate)
      pumpMain(until: { switching.hasEntered }, "agy の起動")
      if changesCommand { agy.changeCommand() }
      switching.release()
      pumpMain(
        until: { Probe.outcomes(hub).count == 2 || !world.pendingTimers.isEmpty }, "agy への切替後の判定")

      XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, .agy)
      XCTAssertEqual(log.texts.count - sent, changesCommand ? 0 : 1)
      XCTAssertEqual(Probe.deliveredCount(hub) - delivered, changesCommand ? 0 : 1)
      XCTAssertEqual(
        Probe.exhaustedLogs(hub).map(\.mode),
        changesCommand ? [.waitingRecovery, .waitingRecovery] : [.waitingRecovery])
      XCTAssertEqual(Probe.isWaitingRecovery(hub), changesCommand)
      XCTAssertEqual(world.pendingTimers.count, changesCommand ? 1 : 0)
      XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), changesCommand ? [input] : [])
    }
  }
}
