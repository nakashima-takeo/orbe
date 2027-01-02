import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
extension HarnessEffortTests {
  func testAgentRechecksEffortWhenAnEarlierFetchFinishesBeforeItsProbeStarts() throws {
    for known in [true, false] {
      let provider = StubHarnessModelProbeProvider()
      HarnessModelProbeProviderFactory.makeOverride = { provider }
      restartApp()
      let hub = try openConversation(.codex)
      Support.prioritize(hub)
      let source = runtime.probeSource(for: .claude, workspaceId: hub.workspaceId)
      let choice = HarnessModelChoice(
        configId: "model", currentValue: Self.large,
        options: [.init(value: Self.large, name: Self.large)])
      let low = HarnessModelProbeOutcome.fetched(
        choice: choice, origin: .acp, efforts: candidates(["low"]))
      provider.outcomes.set([.claude: low])
      let gate = AsyncGate()
      defer { gate.release() }
      provider.gates.set([gate])
      let pending = Task { @MainActor [runtime] in
        await runtime!.probeModels(from: source, condition: .always)
      }
      pumpMain(until: { gate.hasEntered })
      let probe = try XCTUnwrap(hub.agentModelOptionsProbe)
      hub.agentModelOptionsProbe = { kind, condition in
        gate.release()
        let first = await pending.value
        XCTAssertNil(first.result.failureReason)
        provider.outcomes.set([.claude: known ? low : .fetched(choice: choice, origin: .acp)])
        return await probe(kind, condition)
      }
      try callAgent(agentLine(effort: "medium"), in: hub)
      XCTAssertEqual(provider.calls.get().map(\.kind), [.claude, .claude])
      if known {
        XCTAssertEqual(rejections(in: hub).count, 1)
        XCTAssertNil(hub.sessionSnapshot(id: "s2"))
      } else {
        waitForChildOutcomes(1, in: hub)
        XCTAssertEqual(usedEfforts(in: hub, sessionId: "s2"), ["medium"])
      }
    }
  }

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

  func testAgentChecksTheConnectedCLIWhenTheEffortProbeIsInvalidatedBeforeReturn() throws {
    let provider = StubHarnessModelProbeProvider()
    let hub = try openCaller(provider)
    Support.prioritize(hub, Support.fake(.claude, Self.large))
    let workspace = hub.workspaceId
    record(["low"])
    provider.outcomes.set([.claude: fetched(["low"])])
    let probe = try XCTUnwrap(hub.agentModelOptionsProbe)
    let app = try XCTUnwrap(runtime)
    hub.agentModelOptionsProbe = { kind, condition in
      let response = await probe(kind, condition)
      app.invalidateAdapterConfiguration(
        for: kind, scope: .workspace(workspace, affectsFront: false))
      return response
    }
    hub.submitHuman(try agentLine(effort: "medium"))
    waitForChildOutcomes(1, in: hub)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(provider.calls.get().map(\.kind), [.claude])
    XCTAssertEqual(usedEfforts(in: hub, sessionId: "s2"), ["medium"])
  }

  func testAgentReportsAnEffortTheCLIDoesNotOfferAsAChildFailure() throws {
    let provider = StubHarnessModelProbeProvider()
    let hub = try openCaller(provider)
    provider.outcomes.set([.claude: .failed("応答がありません。")])
    let cases = [
      (name: "候補が未取得", isFetched: false, fetches: 0),
      (name: "候補の取り直しに失敗", isFetched: true, fetches: 1),
    ]
    for (index, item) in cases.enumerated() {
      record(["low"])
      if !item.isFetched { runtime.effortCatalog.markUnfetched(for: .claude) }
      provider.calls.set([])
      let count = Support.outcomeCount(in: hub)
      hub.submitHuman(try agentLine(effort: "xhigh"))
      Support.waitForOutcomes(in: hub, atLeast: count + 2)

      let failures = Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }
        .filter { $0.kind == .childFailed }.map(\.shown)
      XCTAssertEqual(failures.count, index + 1, item.name)
      XCTAssertEqual(
        failures.last?.contains("low, medium, high"), true, "\(item.name): \(failures)")
      XCTAssertTrue(usedEfforts(in: hub, sessionId: "s\(index + 2)").isEmpty, item.name)
      XCTAssertEqual(provider.calls.get().count, item.fetches, item.name)
    }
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
