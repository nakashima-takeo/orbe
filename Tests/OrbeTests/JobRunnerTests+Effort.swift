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
      let failure = "could not read the models of claude to check \"\(Effort.large)\": 応答がありません。"
      XCTAssertEqual(reason, changes ? failure : "")
    }
  }

  func testListedAgyEffortIsAcceptedByBothAgentAndJobAfterAConversationReport() throws {
    try Support.stageBundledOrbeMcp()
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let requests = HarnessRequestLog()
    let commands = HarnessAgyConversationCommands()
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandClaude] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
    layer[SettingKeys.harnessAdapterCommandAgy] =
      commands.first + " --cli-effort high --efforts-json '\(Effort.onlySmall)' "
      + requests.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let runtime = harness
    runtime.effectiveSettingsForWorkspace = { _ in EffectiveSettings(layer) }
    openRunner()
    defer { Support.shutdownAll(runtime.hubRegistry) }
    let caller = try commands.open(in: runtime, workspace: Self.workspace, kind: .claude)
    let source = runtime.probeSource(for: .agy, workspaceId: Self.workspace)
    let model = Effort.small
    models.outcomes.set([
      .agy: .fetched(
        choice: .init(
          configId: "model", currentValue: model, options: [.init(value: model, name: model)]),
        origin: .cliModels,
        efforts: [model: .init(options: [.init(value: "low", detail: nil)], recommended: nil)])
    ])
    Support.awaitMainVoid { _ = await runtime.probeModels(from: source, condition: .always) }
    let report = HarnessReportedEffort([
      HarnessACPConfigOption(
        id: "effort", name: "effort", category: "thought_level", currentValue: "high",
        options: [.init(value: "high", name: "high")])
    ])
    runtime.effortCatalog.record(
      .reported(kind: .agy, model: model, effort: report, connectedAt: .now, source: source))
    XCTAssertEqual(
      runtime.effortCatalog.candidates(for: source, model: model)?.options.map(\.value), ["high"])
    let json = try Support.awaitMain {
      try await runtime.listModels(
        .init(cli: .agy, refresh: false), workspaceId: Self.workspace, currentHub: caller)
    }
    let entry = HarnessJSONValue.parse(line: Data(json.utf8))?["clis"]?.arrayValue?.first
    let values = entry?["models"]?.arrayValue?.first?["efforts"]?.arrayValue
    XCTAssertEqual(values, [.string("low")])
    let effort = try XCTUnwrap(values?.first?.stringValue)
    caller.submitHuman(
      try Support.toolLine(
        "Agent", ["cli": "agy", "model": model, "effort": effort, "prompt": "!say 委譲"]))
    Support.waitForOutcomes(in: caller, atLeast: 1)
    XCTAssertEqual(caller.sessionSnapshot(id: "s2")?.kind, .agy)
    guard caller.sessionSnapshot(id: "s2") != nil else { return }
    Support.waitForOutcomes(in: caller, sessionId: "s2", atLeast: 1)
    try register(
      "job", steps: [Self.agent("a", "!say ジョブ", ["cli": "agy", "model": model, "effort": effort])])
    let run = try ended(start("job"))
    XCTAssertEqual(run.status, .succeeded, run.steps["a"]?.reason ?? "")
    XCTAssertEqual(
      requests.sent.filter {
        $0.split(separator: "=", maxSplits: 1).first == "thought_level" || $0 == "session/prompt"
      },
      ["thought_level=low", "session/prompt", "thought_level=low", "session/prompt"])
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

extension JobRunnerTests {
  func testCancelledAgyProbeChecksTheNewCommandsFetchedEffortBeforeAgentAndJobLaunch() throws {
    try checkCancelledAgyProbe(known: true, accepts: false)
  }

  func testCancelledAgyProbeAcceptsNewEffortForAgentAndJobAfterRecheck() throws {
    try checkCancelledAgyProbe(known: true, accepts: true)
  }

  func testCancelledAgyProbeQueriesTheNewCommandBeforeAgentAndJobLaunch() throws {
    try checkCancelledAgyProbe(known: false, accepts: false)
  }

  private func checkCancelledAgyProbe(known: Bool, accepts: Bool) throws {
    try Support.stageBundledOrbeMcp()
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let runtime = harness
    let commands = HarnessAgyConversationCommands()
    let model = "gemini-x"
    let requests = HarnessRequestLog()
    requests.clear()
    let target =
      commands.second + " --add-model \(model) "
      + #"--efforts-json '{"gemini-x":{"values":["low","max"]}}' "#
      + requests.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    var command = commands.first
    var destination = target
    runtime.effectiveSettingsForWorkspace = { id in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandClaude] =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
      layer[SettingKeys.harnessAdapterCommandAgy] = id == Self.workspace ? command : destination
      return EffectiveSettings(layer)
    }
    openRunner()
    defer { Support.shutdownAll(runtime.hubRegistry) }
    let caller = try openCaller(in: runtime)
    func offer(_ values: [String]) {
      let options = values.map { HarnessEffortOption(value: $0, detail: nil) }
      models.outcomes.set([
        .agy: .fetched(
          choice: .init(
            configId: "model", currentValue: model, options: [.init(value: model, name: model)]),
          origin: .cliModels, efforts: [model: .init(options: options, recommended: nil)])
      ])
    }
    for job in [false, true] {
      requests.clear()
      offer(["low"])
      let marker = " --add-model " + (job ? "second-job" : "first-child")
      let prior = commands.first + marker
      command = prior
      destination = target + marker
      if known {
        let source = runtime.probeSource(for: .agy, workspaceId: UUID())
        Support.awaitMainVoid { _ = await runtime.probeModels(from: source, condition: .always) }
      }
      let calls = try launchAfterChange(
        caller, models: models, job: job, accepts: accepts
      ) {
        offer(accepts ? ["low", "max"] : ["low"])
        command = destination
        runtime.invalidateAdapterConfiguration(
          for: .agy,
          scope: .workspace(Self.workspace, affectsFront: false, commands: .matching(prior)))
      }
      XCTAssertEqual(calls, [prior, destination])
      XCTAssertEqual(requests.sent.filter { $0 == "session/prompt" }.count, accepts ? 1 : 0)
    }
  }

  private func openCaller(in runtime: HarnessRuntime) throws -> HarnessHub {
    try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: Self.workspace, kind: .claude, model: "fake-small",
          launcher: runtime.makeAdapterLauncher {
            runtime.effectiveSettingsForWorkspace(Self.workspace)
          }))
    }
  }

  private func launchAfterChange(
    _ caller: HarnessHub, models: StubHarnessModelProbeProvider, job: Bool, accepts: Bool,
    change: () -> Void
  ) throws -> [String?] {
    let model = "gemini-x"
    let gate = AsyncGate()
    defer { gate.release() }
    models.gates.set([gate])
    models.calls.set([])
    let run: UUID?
    if job {
      try register(
        "job",
        steps: [
          Self.agent("a", "!say ジョブ", ["cli": "agy", "model": model, "effort": "max"])
        ])
      run = try start("job")
    } else {
      run = nil
      caller.submitHuman(
        try Support.toolLine(
          "Agent",
          [
            "cli": "agy", "model": model, "effort": "max", "prompt": "!say 委譲",
          ]))
    }
    pumpMain(until: { gate.hasEntered }, "設定変更前の候補取得")
    change()
    gate.release()
    if let run {
      XCTAssertEqual(try ended(run).status, accepts ? .succeeded : .failed)
    } else {
      Support.waitForOutcomes(in: caller, atLeast: accepts ? 2 : 1)
      let rejected = caller.entries(forSession: "s1").filter {
        if case .toolRejected(tool: "Agent", _, _) = $0 { return true }
        return false
      }
      XCTAssertEqual(rejected.count, accepts ? 0 : 1)
      XCTAssertEqual(caller.sessionSnapshot(id: "s2")?.kind, accepts ? .agy : nil)
    }
    return models.calls.get().map(\.command)
  }
}
