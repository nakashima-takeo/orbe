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
    XCTAssertTrue(response.contains("起動先は claude/fake-large（effort: medium）です。"), response)

    let refusal = "は claude/fake-large の選択肢にないため、子エージェントを起動できません。\n"
    struct Case {
      let outcome: HarnessModelProbeOutcome
      var effort = "max"
      let fetches: Int
      let error: String
    }
    let cases = [
      Case(
        outcome: fetched(["low", "high"]), fetches: 1,
        error: "effort「max」\(refusal)選べる値: low, high"),
      Case(
        outcome: .failed("応答がありません。"), fetches: 1,
        error: "effort「max」\(refusal)選べる値: low, high\n"
          + "effort の候補を取り直せなかったため、取得済みの候補で確認しました。理由: 応答がありません。"),
      Case(
        outcome: fetched([]), effort: "default", fetches: 0,
        error: "effort「default」\(refusal)選べる値: low, high"),
      Case(
        outcome: fetched([]), fetches: 1,
        error: "effort「max」\(refusal)このモデルは effort を変えられません。effort を省いてください。"),
    ]
    for item in cases {
      provider.outcomes.set([.claude: item.outcome])
      provider.calls.set([])
      try callAgent(agentLine(effort: item.effort), in: hub)
      XCTAssertEqual(rejections(in: hub).last, item.error)
      XCTAssertEqual(provider.calls.get().count, item.fetches, item.error)
    }
    runtime.effortCatalog.markUnfetched(for: .claude)
    try callAgent(agentLine(effort: "default"), in: hub)
    XCTAssertEqual(
      rejections(in: hub).last,
      "effort「default」\(refusal)選べる値を "
        + "\(HarnessMessages.toolReference(#"ListModels(cli: "claude", refresh: true)"#)) "
        + "で確認するか、effort を省いてください。")
    XCTAssertNil(hub.sessionSnapshot(id: "s3"))
  }

  func testAgentReportsAnEffortTheCLIDoesNotAcceptAsAChildFailure() throws {
    let unavailable = "選べる値: low, medium, high"
    for (effort, reason) in [("xhigh", unavailable), ("low", "unknown effort: low")] {
      let provider = StubHarnessModelProbeProvider()
      let hub = try openCaller(provider, launcher: launcher(["--reject-effort", "low"]))

      hub.submitHuman(try agentLine(effort: effort))
      Support.waitForOutcomes(in: hub, atLeast: 2)

      let failure = try XCTUnwrap(
        Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.first {
          $0.kind == .childFailed
        })
      XCTAssertTrue(failure.shown.contains(reason), failure.shown)
      XCTAssertTrue(usedEfforts(in: hub, sessionId: "s2").isEmpty)
      XCTAssertTrue(provider.calls.get().isEmpty, "候補が未取得なら起動の前に取得しない")
    }
  }

  func testEffortIsNotCarriedToTheFallbackTarget() throws {
    let hub = try openCaller(StubHarnessModelProbeProvider())
    try setDefault("medium", .codex)
    let world = HarnessFallbackWorld(chain: [Support.fake(.codex)])
    world.exhaust(.claude)
    world.install(on: hub)

    hub.submitHuman(try agentLine(effort: "low"))
    waitForChildOutcomes(1, in: hub)
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertEqual(usedEfforts(in: hub, sessionId: "s2"), ["medium"])
    XCTAssertFalse(sentEfforts().contains("low"))
    let response = Support.messages(in: hub, sessionId: "s1")
    XCTAssertTrue(
      response.contains(
        "起動先は codex/fake-small です。"
          + "指定の claude/fake-large（effort: low）は利用不可のためフォールバックしました。"
          + "指定した effort は使わず、起動先のモデルの既定で動きます。"), response)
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

  private func openCaller(
    _ provider: StubHarnessModelProbeProvider, launcher: HarnessAdapterLauncher? = nil
  ) throws -> HarnessHub {
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    restartApp()
    let hub = try openConversation(launcher: launcher)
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
