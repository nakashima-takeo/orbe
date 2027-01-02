import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  private static let steered = "割り込んだ文"

  func testInputSentIntoExhaustedTurnIsCarriedToTheNextCLIAndTurnAcceptsMore() throws {
    for progress in ["", "!say 前半\n"] {
      let log = HarnessPromptLog()
      let (hub, _) = try startHub(
        chain: [Support.fake(.claude), Support.fake(.codex)],
        launcher: Support.fakeLauncher(defaultArgs: ["--steering"] + log.launchArguments))
      defer { Support.shutdown(hub) }
      let sentBefore = log.texts.count

      Support.startSteerableTurn(
        progress + "!await-steer\n!prompt-error-on claude/fake-small -32003 {}", in: hub)
      try Support.queueAndSendNow(Self.steered, in: hub)
      pumpMain(
        until: { hub.rootSession.kind == .codex && hub.acceptsSteering }, timeout: Support.timeout,
        "引き継いだターンも割り込みを受け付ける")
      try Support.queueAndSendNow("続けて割り込む文", in: hub)
      Support.waitForOutcomes(in: hub, atLeast: 1)

      let prompts = log.texts.dropFirst(sentBefore)
      XCTAssertEqual(prompts.map { $0.contains(Self.steered) }, [false, true], "進捗: \(progress)")
      XCTAssertEqual(Probe.deliveredCount(hub), 3, "引き継ぎで発言を重ねて記録しない")
      guard case .completed = Probe.outcomes(hub).last else {
        return XCTFail("続行したターンは完了する: \(Probe.outcomes(hub))")
      }
    }
  }

  func testInputSentIntoTurnWaitingForRecoveryReachesCLIWhenWorkResumes() throws {
    for resumesByNewInput in [false, true] {
      let log = HarnessPromptLog()
      let (hub, world) = try startHub(
        chain: [Support.fake(.claude)],
        launcher: Support.fakeLauncher(defaultArgs: ["--steering"] + log.launchArguments))
      defer { Support.shutdown(hub) }
      let sentBefore = log.texts.count
      Support.startSteerableTurn("!say 前半\n!await-steer\n!prompt-error -32003 {}", in: hub)
      try Support.queueAndSendNow(Self.steered, in: hub)
      pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")

      if resumesByNewInput {
        hub.submitHuman("新しい入力")
      } else {
        world.recover(.claude)
        world.fireLatestTimer()
      }
      Support.waitForOutcomes(in: hub, atLeast: 1)

      XCTAssertEqual(
        log.texts.dropFirst(sentBefore).map { $0.contains(Self.steered) }, [false, true],
        "新しい入力で再開: \(resumesByNewInput)")
    }
  }

  func testInputSentIntoTurnStoppedByExhaustionReachesCLIInNextTurn() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    for (stops, restarts) in [(false, false), (false, true), (true, false), (true, true)] {
      let label = "停止: \(stops)・再起動: \(restarts)"
      let log = HarnessPromptLog()
      let launcher = Support.fakeLauncher(defaultArgs: ["--steering"] + log.launchArguments)
      var (hub, world) = try startHub(
        chain: [Support.fake(.claude)], launcher: launcher, store: store)
      defer { Support.shutdown(hub) }
      Support.startSteerableTurn(
        "\(try Support.questionLine())\n!await-steer\n!prompt-error -32003 {}", in: hub)
      world.availableAdapters = []
      try Support.queueAndSendNow(Self.steered, in: hub)
      Support.waitForOutcomes(in: hub, atLeast: 1)
      XCTAssertNotNil(hub.rootExhaustedStopBanner, "前提: 回復を待たずに停止する")

      world.availableAdapters = nil
      if stops { hub.interrupt() }
      if restarts {
        Support.shutdown(hub)
        let id = hub.conversationId
        hub = try Support.awaitMain {
          try await HarnessHub.resume(
            saved: store.loadConversation(id: id),
            options: Support.makeResumeOptions(launcher: launcher, store: store))
        }
      }
      for text in ["続き", "その次"] {
        let next = Support.outcomeCount(in: hub) + 1
        hub.submitHuman(text)
        Support.waitForOutcomes(in: hub, atLeast: next)
      }

      XCTAssertEqual(
        log.texts.suffix(2).map { $0.components(separatedBy: Self.steered).count - 1 }, [1, 0],
        label)
    }
  }
}
