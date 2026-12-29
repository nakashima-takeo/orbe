import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
extension HarnessEffortTests {
  func testAgentReadsTheEffortsAgainBeforeRejectingAValue() throws {
    let provider = StubHarnessModelProbeProvider()
    let hub = try openCaller(provider)
    record(["low"])

    provider.outcomes.set([.claude: fetched(["low", "medium"])])
    hub.submitHuman(try agentLine(effort: "medium"))
    waitForChildOutcomes(1, in: hub)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(provider.calls.get().count, 1)
    XCTAssertEqual(usedEfforts(in: hub, sessionId: "s2"), ["medium"])
    let response = Support.messages(in: hub, sessionId: "s1")
    XCTAssertTrue(response.contains("claude/fake-large（effort: medium）"), response)

    provider.outcomes.set([.claude: fetched(["low", "high"])])
    provider.calls.set([])
    try callAgent(agentLine(effort: "max"), in: hub)
    let errors = rejections(in: hub)
    XCTAssertEqual(errors.count, 1)
    for part in ["max", "claude/fake-large", "low, high"] {
      XCTAssertEqual(errors.last?.contains(part), true, "\(part): \(errors)")
    }
    XCTAssertEqual(provider.calls.get().count, 1)
    XCTAssertNil(hub.sessionSnapshot(id: "s3"))
  }

  func testAgentLeavesTheEffortToTheCLIWhenTheEffortsCannotBeReadAgain() throws {
    let provider = StubHarnessModelProbeProvider()
    let hub = try openCaller(provider)
    record(["low"])

    provider.outcomes.set([.claude: .failed("応答がありません。")])
    hub.submitHuman(try agentLine(effort: "medium"))
    waitForChildOutcomes(1, in: hub)
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertEqual(provider.calls.get().count, 1)
    XCTAssertEqual(rejections(in: hub), [])
    XCTAssertEqual(usedEfforts(in: hub, sessionId: "s2"), ["medium"])
  }

  func testAgentReportsAnEffortTheCLIDoesNotOfferAsAChildFailure() throws {
    let provider = StubHarnessModelProbeProvider()
    let hub = try openCaller(provider)

    hub.submitHuman(try agentLine(effort: "xhigh"))
    Support.waitForOutcomes(in: hub, atLeast: 2)

    let failure = try XCTUnwrap(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.first {
        $0.kind == .childFailed
      })
    XCTAssertTrue(failure.shown.contains("low, medium, high"), failure.shown)
    XCTAssertTrue(usedEfforts(in: hub, sessionId: "s2").isEmpty)
    XCTAssertTrue(provider.calls.get().isEmpty, "候補が未取得なら起動の前に取得しない")
  }

  func testAgentRejectsAnEffortWithoutAModelOrWithResume() throws {
    let hub = try openCaller(StubHarnessModelProbeProvider())
    let cases: [([String: Any], String)] = [
      (["effort": "low"], HarnessMessages.agentEffortNeedsModelError),
      (["effort": "low", "cli": "claude"], HarnessMessages.agentEffortNeedsModelError),
      (["effort": "low", "resume": "s2"], HarnessMessages.agentResumeExclusiveError),
    ]
    for (arguments, error) in cases {
      let line = try Support.toolLine(
        "Agent", arguments.merging(["prompt": "!say x"]) { value, _ in value })
      try callAgent(line, in: hub)
      XCTAssertEqual(rejections(in: hub).last, error)
    }
    XCTAssertNil(hub.sessionSnapshot(id: "s2"))
  }

  private func openCaller(_ provider: StubHarnessModelProbeProvider) throws -> HarnessHub {
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    restartApp()
    let hub = try openConversation()
    Support.prioritize(hub)
    return hub
  }

  private func candidates(_ efforts: [String]) -> [String: HarnessEffortCandidates] {
    let options = efforts.map { HarnessEffortOption(value: $0, detail: nil) }
    return [Self.large: HarnessEffortCandidates(options: options, recommended: nil)]
  }

  private func record(_ efforts: [String]) {
    runtime.effortCatalog.recordFetched(candidates(efforts), for: .claude, startedAt: .now)
  }

  private func fetched(_ efforts: [String]) -> HarnessModelProbeOutcome {
    .fetched(
      choice: HarnessModelChoice(configId: "model", currentValue: Self.small, options: []),
      origin: .acp, efforts: candidates(efforts))
  }

  private func agentLine(effort: String) throws -> String {
    try Support.toolLine(
      "Agent", ["cli": "claude", "model": Self.large, "effort": effort, "prompt": "!say x"])
  }

  private func callAgent(_ line: String, in hub: HarnessHub) throws {
    let count = Support.outcomeCount(in: hub)
    hub.submitHuman(line)
    Support.waitForOutcomes(in: hub, atLeast: count + 1)
  }

  private func rejections(in hub: HarnessHub) -> [String] {
    hub.entries(forSession: "s1").compactMap {
      if case .toolRejected(tool: "Agent", let error, _) = $0 { return error }
      return nil
    }
  }
}
