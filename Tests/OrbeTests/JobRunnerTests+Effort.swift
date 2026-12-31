import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  private typealias Support = HarnessEngineTestSupport
  private typealias Effort = HarnessEffortTestCase

  func testAnAgentStepAndItsContinuationRunWithTheEffortOfTheStep() throws {
    let requests = HarnessRequestLog()
    let models = try openRunner(requests)
    try readEfforts(["medium"], from: models)
    models.outcomes.set([.claude: fetched(["low", "medium"])])
    try register(
      "job",
      steps: [
        agent("low"),
        Self.agent("b", "!say y", ["dependsOn": ["a"], "continueFrom": "a"]),
      ])

    let run = try ended(start("job"))

    XCTAssertEqual(run.status, .succeeded, run.steps["a"]?.reason ?? "")
    XCTAssertEqual(models.calls.get().count, 1, "取得済みの候補に無い値は、候補を取り直して確かめる")
    XCTAssertEqual(
      requests.sent.filter { $0.hasPrefix("effort=") || $0 == "session/prompt" },
      ["effort=low", "session/prompt", "effort=low", "session/prompt"])
    let conversation = try XCTUnwrap(run.steps["b"]?.state.result?.conversation).uuidString
    let session = try harness.conversationStore.loadConversation(id: conversation).sessions[0]
    XCTAssertEqual(session.model, Effort.large)
    XCTAssertEqual(session.effort, "low")
  }

  func testAnAgentStepWithAnUnusableEffortFailsWithTheEffortsItCanUse() throws {
    let requests = HarnessRequestLog()
    let models = try openRunner(requests)
    let known = fetched(["low", "high"])
    struct Case {
      let effort: String
      var isFetched = true
      let outcome: HarnessModelProbeOutcome
      let fetches: Int
      let told: [String]
    }
    let cases = [
      Case(
        effort: "max", outcome: .failed("応答がありません。"), fetches: 1,
        told: ["low, medium, high"]),
      Case(effort: "max", outcome: known, fetches: 1, told: ["low, high"]),
      Case(effort: "default", isFetched: false, outcome: known, fetches: 0, told: []),
      Case(
        effort: "xhigh", isFetched: false, outcome: known, fetches: 0,
        told: ["low, medium, high"]),
    ]
    try readEfforts(["low"], from: models)
    for (index, item) in cases.enumerated() {
      if !item.isFetched { harness.effortCatalog.markUnfetched(for: .claude) }
      models.outcomes.set([.claude: item.outcome])
      models.calls.set([])
      try register("job\(index)", steps: [agent(item.effort)])

      let run = try ended(start("job\(index)"))

      XCTAssertEqual(run.status, .failed, "\(item)")
      let reason = run.steps["a"]?.reason ?? ""
      for part in ["\"\(item.effort)\"", "claude/fake-large"] + item.told {
        XCTAssertTrue(reason.contains(part), "\(part): \(reason)")
      }
      XCTAssertEqual(models.calls.get().count, item.fetches, "\(item)")
    }
    XCTAssertFalse(requests.sent.contains("session/prompt"))
  }

  func testAnAgentStepDoesNotUseModelsFetchedBeforeItsCommandChanged() throws {
    let models = try openRunner(HarnessRequestLog())
    for changes in [true, false] {
      try readEfforts(["low"], from: models)
      models.outcomes.set([.claude: .failed("応答がありません。")])
      if changes {
        let settings = Self.fakeHarnessSettings(options: " --add-model other")
        harness.effectiveSettingsForWorkspace = { _ in settings }
        harness.invalidateAdapterConfiguration(for: .claude)
      }
      let step = Self.agent("a", "!say x", ["cli": "claude", "model": Effort.large])
      try register("job\(changes)", steps: [step])

      let run = try ended(start("job\(changes)"))

      let reason = run.steps["a"]?.reason ?? ""
      XCTAssertEqual(run.status, changes ? .failed : .succeeded, reason)
      XCTAssertEqual(models.calls.get().count, changes ? 1 : 0)
      XCTAssertEqual(reason.contains("could not read the models of claude"), changes, reason)
      XCTAssertEqual(reason.contains("応答がありません。"), changes, reason)
    }
  }

  private func openRunner(_ requests: HarnessRequestLog) throws -> StubHarnessModelProbeProvider {
    try Support.stageBundledOrbeMcp()
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    let arguments = requests.launchArguments + ["--efforts-json", Effort.bothModels]
    let settings = Self.fakeHarnessSettings(options: arguments.map { " '\($0)'" }.joined())
    harness.effectiveSettingsForWorkspace = { _ in settings }
    openRunner()
    return models
  }

  private func readEfforts(
    _ efforts: [String], from models: StubHarnessModelProbeProvider
  ) throws {
    models.outcomes.set([.claude: fetched(efforts)])
    let settings = harness.effectiveSettingsForWorkspace(Self.workspace)
    let command = settings[SettingKeys.harnessAdapterCommandClaude]
    _ = try Support.awaitMain { [harness] in
      await harness.modelProbeStore.fetchModels(
        for: .claude, customAdapterCommand: .some(command), condition: .always)
    }
    models.calls.set([])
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
