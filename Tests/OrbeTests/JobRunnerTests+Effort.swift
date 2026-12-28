import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  private typealias Support = HarnessEngineTestSupport
  private typealias Effort = HarnessEffortTestCase

  func testAnAgentStepAndItsContinuationRunWithTheEffortOfTheStep() throws {
    let requests = HarnessRequestLog()
    let models = try openRunner(requests)
    models.outcomes.set([.claude: fetched(["low", "medium", "high"])])
    try register(
      "job",
      steps: [
        agent("low"),
        Self.agent("b", "!say y", ["dependsOn": ["a"], "continueFrom": "a"]),
      ])

    let run = try ended(start("job"))

    XCTAssertEqual(run.status, .succeeded, run.steps["a"]?.reason ?? "")
    XCTAssertEqual(requests.sent.filter { $0.hasPrefix("effort=") }, ["effort=low", "effort=low"])
    let conversation = try XCTUnwrap(run.steps["b"]?.state.result?.conversation).uuidString
    let session = try harness.conversationStore.loadConversation(id: conversation).sessions[0]
    XCTAssertEqual(session.model, Effort.large)
    XCTAssertEqual(session.effort, "low")
  }

  func testAnAgentStepWithAnUnusableEffortFailsWithTheEffortsItCanUse() throws {
    let models = try openRunner(HarnessRequestLog(), options: " --reject-effort low")
    let known = fetched(["low", "medium", "high"])
    struct Case {
      let effort: String
      var isFetched = true
      let outcome: HarnessModelProbeOutcome
      let fetches: Int
      let reason: String
    }
    let refusal = "is not an effort of claude/fake-large"
    let cases = [
      Case(
        effort: "max", outcome: known, fetches: 1,
        reason: "\"max\" \(refusal); its efforts are low, medium, high"),
      Case(
        effort: "max", outcome: .failed("応答がありません。"), fetches: 1,
        reason: "\"max\" \(refusal); its efforts are low, medium, high "
          + "(could not read the efforts again: 応答がありません。)"),
      Case(
        effort: "max", outcome: fetched([]), fetches: 1,
        reason: "claude/fake-large has no effort setting; remove effort"),
      Case(
        effort: "default", isFetched: false, outcome: known, fetches: 0,
        reason: "\"default\" \(refusal); remove effort to use the default of the model"),
      Case(
        effort: "xhigh", isFetched: false, outcome: known, fetches: 0,
        reason: "\"xhigh\" \(refusal); its efforts are low, medium, high"),
      Case(
        effort: "low", outcome: known, fetches: 0,
        reason: "ACP RPC エラー（session/set_config_option, code -32602）: unknown effort: low"),
    ]
    models.outcomes.set([.claude: known])
    _ = try Support.awaitMain { [harness] in
      await harness.modelProbeStore.fetchModels(for: .claude, condition: .always)
    }
    for (index, item) in cases.enumerated() {
      if !item.isFetched { harness.effortCatalog.markUnfetched(for: .claude) }
      models.outcomes.set([.claude: item.outcome])
      models.calls.set([])
      try register("job\(index)", steps: [agent(item.effort)])

      let run = try ended(start("job\(index)"))

      XCTAssertEqual(run.steps["a"]?.reason, item.reason)
      XCTAssertEqual(models.calls.get().count, item.fetches, item.reason)
    }
  }

  private func openRunner(
    _ requests: HarnessRequestLog, options: String = ""
  ) throws -> StubHarnessModelProbeProvider {
    try Support.stageBundledOrbeMcp()
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    let arguments = requests.launchArguments + ["--efforts-json", Effort.bothModels]
    let settings = Self.fakeHarnessSettings(
      options: arguments.map { " '\($0)'" }.joined() + options)
    harness.effectiveSettingsForWorkspace = { _ in settings }
    openRunner()
    return models
  }

  private func agent(_ effort: String) -> JobFields {
    Self.agent("a", "!say x", ["cli": "claude", "model": Effort.large, "effort": effort])
  }

  private func fetched(_ efforts: [String]) -> HarnessModelProbeOutcome {
    let options = efforts.map { HarnessEffortOption(value: $0, detail: nil) }
    return .fetched(
      choice: HarnessModelChoice(
        configId: "model", currentValue: Effort.small,
        options: [Effort.small, Effort.large].map { HarnessACPSelectOption(value: $0, name: $0) }),
      origin: .acp,
      efforts: [Effort.large: HarnessEffortCandidates(options: options, recommended: nil)])
  }
}
