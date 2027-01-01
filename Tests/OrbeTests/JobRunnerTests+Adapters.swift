import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  private typealias Support = HarnessEngineTestSupport

  private static let place = "Install or fix it in Settings > Harness > ACP Adapters."

  func testJobChecksItsExplicitModelAgainstTheCurrentAdapterAfterRestart() throws {
    try Support.stageBundledOrbeMcp()
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    func offered(_ id: String) -> HarnessModelProbeOutcome {
      .fetched(
        choice: .init(configId: "model", currentValue: "", options: [.init(value: id, name: id)]),
        origin: .cliModels,
        efforts: [id: .init(options: [.init(value: "low", detail: nil)], recommended: nil)])
    }
    provider.outcomes.set([.agy: offered("x")])
    do {
      let earlier = HarnessRuntime.open(for: .absentOrEmpty)
      defer { earlier.finalizeForTermination() }
      let result = try Support.awaitMain {
        await earlier.modelProbeStore.fetchModels(
          for: .agy, customAdapterCommand: "a acp", condition: .always)
      }
      XCTAssertNil(result.failureReason)
    }
    let current = "'\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy"
    var settings = SettingsLayer()
    settings[SettingKeys.harnessAdapterCommandAgy] = current
    harness.effectiveSettingsForWorkspace = { _ in EffectiveSettings(settings) }
    XCTAssertEqual(harness.hubRegistry.cachedModelChoice(for: .agy)?.options.map(\.value), ["x"])
    provider.outcomes.set([.agy: offered("fake-large")])
    openRunner()
    try register(
      "named", steps: [Self.agent("a", "!say y", ["cli": "agy", "model": "fake-large"])])
    let run = try ended(start("named"))
    XCTAssertEqual(run.status, .succeeded, run.steps["a"]?.reason ?? "")
    XCTAssertEqual(run.result("a")?.output, "y")
    XCTAssertEqual(provider.calls.get().map(\.command), ["a acp", current])
  }

  func testExplicitJobModelUsesItsWorkspaceDuringAndAfterAnotherConversation() throws {
    try Support.stageBundledOrbeMcp()
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    let first = UUID()
    let commands = HarnessAgyConversationCommands()
    harness.effectiveSettingsForWorkspace = { commands.settings(first: $0 == first) }
    models.outcomes.set([
      .agy: .fetched(
        choice: .init(
          configId: "model", currentValue: "", options: [.init(value: "gemini-y", name: "Y")]),
        origin: .cliModels)
    ])
    openRunner()
    try register("named", steps: [Self.agent("a", "!say y", ["cli": "agy", "model": "gemini-y"])])
    for closed in [false, true] {
      _ = try commands.open(in: harness, workspace: first)
      if closed { Support.shutdownAll(harness.hubRegistry) }
      defer { Support.shutdownAll(harness.hubRegistry) }
      let run = try ended(start("named"))
      XCTAssertEqual(run.status, .succeeded, run.steps["a"]?.reason ?? "")
      XCTAssertEqual(run.result("a")?.output, "y")
    }
    XCTAssertEqual(models.calls.get().map(\.command), [commands.second, commands.second])
  }

  func testAnAgentStartsOnceItsAdapterIsInstalled() throws {
    let gate = AsyncGate()
    let models = StubHarnessModelProbeProvider()
    models.outcomes.set([
      .codex: .fetched(
        choice: HarnessModelChoice(
          configId: "model", currentValue: "fake-small",
          options: [HarnessACPSelectOption(value: "fake-small", name: "Small")]),
        origin: .acp)
    ])
    HarnessModelProbeProviderFactory.makeOverride = { models }
    try installCodex { _ = await gate.wait() }
    pumpMain(until: { gate.hasEntered }, "前提: 導入中")
    let runs = try [["cli": "codex"], ["cli": "codex", "model": "fake-small"]].enumerated().map {
      try register("job\($0)", steps: [Self.agent("a", "!say x", $1)])
      return try start("job\($0)")
    }
    XCTAssertTrue(holds(for: 0.3) { runs.allSatisfy { runner.runs[$0]?.status == .running } })
    XCTAssertTrue(harness.hubRegistry.activeHubs.isEmpty)

    gate.release()

    for id in runs {
      let run = try ended(id)
      XCTAssertEqual(run.status, .succeeded, run.steps["a"]?.reason ?? "")
      XCTAssertEqual(try cli(of: run, "a"), .codex)
    }
  }

  func testAnAgentWaitingForItsAdapterStopsAtOnce() throws {
    let gate = AsyncGate()
    try installCodex(isTimed: true) { _ = await gate.wait() }
    pumpMain(until: { gate.hasEntered }, "前提: 導入中")
    let agents = try agentsWaitingForCodex(["timeoutSeconds": 60])
    for (step, begin) in agents {
      let timedOut = try begin()
      try pass(60, "導入を待つ間の打ち切り")
      XCTAssertEqual(try ended(timedOut).steps[step]?.reason, "timed out after 60 s")

      let cancelled = try begin()
      _ = try reservation(after: 60, "前提: 待っている")
      try runner.cancel(cancelled)
      XCTAssertEqual(try ended(cancelled).status, .cancelled, step)
    }
    let ids = try agents.map { try $0.begin() }
    let stopped = try XCTUnwrap(runner.beginShutdown())
    Support.awaitMainVoid { await stopped.value }

    for id in ids { XCTAssertEqual(try stored(id).status, .cancelled) }
    XCTAssertFalse(harness.hubRegistry.hasAnyLiveEntries)
    XCTAssertEqual(harness.adapterCoordinator.installingKinds, [.codex], "導入は続く")
  }

  func testAnAgentWhoseFolderDisappearsDuringTheInstallFails() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("worktree", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    folders[Self.workspace] = folder.path
    let gate = AsyncGate()
    try installCodex { _ = await gate.wait() }
    pumpMain(until: { gate.hasEntered }, "前提: 導入中")
    let agents = try agentsWaitingForCodex()
    let ids = try agents.map { try $0.begin() }
    try FileManager.default.removeItem(at: folder)

    gate.release()

    for (id, agent) in zip(ids, agents) {
      XCTAssertEqual(
        try ended(id).steps[agent.step]?.reason,
        "the folder to run in does not exist: \(folder.path)")
    }
  }

  func testAnAgentWhoseAdapterCannotBeInstalledFailsOrUsesTheNextCLI() throws {
    let gate = AsyncGate()
    try installCodex(customizing: [.claude]) {
      _ = await gate.wait()
      throw HarnessAdapterError.httpError(statusCode: 503)
    }
    pumpMain(until: { gate.hasEntered }, "前提: 導入中")
    try prioritize(.codex, .claude)
    try register("named", steps: [Self.agent("a", "!say x", ["cli": "codex"])])
    try register("any", steps: [Self.agent("a", "!say x")])
    let named = try start("named")
    let any = try start("any")
    XCTAssertTrue(holds(for: 0.3) { runner.runs[any]?.status == .running })

    gate.release()

    XCTAssertEqual(
      try ended(named).steps["a"]?.reason,
      "codex/fake-small cannot be used: ACP adapter for codex was not found."
        + " The installation failed: HTTP error response (status 503). \(Self.place)")
    let run = try ended(any)
    XCTAssertEqual(run.status, .succeeded, run.steps["a"]?.reason ?? "")
    XCTAssertEqual(try cli(of: run, "a"), .claude)
  }

  func testAnAgentWithoutItsAdapterFailsWithTheCause() throws {
    try Support.stageBundledOrbeMcp()
    let settings = Self.fakeHarnessSettings([])
    harness.effectiveSettingsForWorkspace = { _ in settings }
    openRunner()
    try registerUnchecked("named", steps: [Self.agent("a", "!say x", ["cli": "codex"])])
    try registerUnchecked("any", steps: [Self.agent("a", "!say x")])

    XCTAssertEqual(
      try ended(start("named")).steps["a"]?.reason,
      "codex cannot be used: ACP adapter for codex was not found. \(Self.place)")
    XCTAssertEqual(
      try ended(start("any")).steps["a"]?.reason,
      "no agent CLI can be used: No available ACP adapter was found. \(Self.place)")

    harness.adapterCoordinator.fetchRegistry()
    pumpMain(until: { harness.adapterCoordinator.registryError != nil }, "前提: 確認に失敗する")
    let reason = try XCTUnwrap(ended(start("named")).steps["a"]?.reason)
    XCTAssertTrue(
      reason.contains("was not found. The Official Registry could not be read: "), reason)
  }

  private func installCodex(
    customizing kinds: [HarnessAgentKind] = [], isTimed: Bool = false,
    beforeDownload: @escaping @Sendable () async throws -> Void
  ) throws {
    try Support.stageBundledOrbeMcp()
    let transport = try HarnessAdapterTestSupport.makeRegistryTransport(
      [
        .codex: .binary(
          script: "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style codex \"$@\"\n")
      ], beforeDownload: beforeDownload)
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    let settings = Self.fakeHarnessSettings(kinds)
    harness.effectiveSettingsForWorkspace = { _ in settings }
    openRunner(isTimed: isTimed)
    let coordinator = harness.adapterCoordinator
    coordinator.fetchRegistry()
    pumpMain(until: { coordinator.registrySnapshot != nil }, "前提: Registry の確認")
    coordinator.install(kind: .codex)
  }

  private func agentsWaitingForCodex(
    _ fields: JobFields = [:]
  ) throws -> [(step: String, begin: () throws -> UUID)] {
    try register("new", steps: [Self.agent("a", "!say x", fields.merging(["cli": "codex"]) { $1 })])
    try register(
      "continued",
      steps: [
        Self.agent("a", "!say 1", ["cli": "codex"]),
        Self.agent(
          "b", "!say 2", fields.merging(["continueFrom": "a", "dependsOn": ["a"]]) { $1 }),
      ])
    let withoutCodex = harness.effectiveSettingsForWorkspace
    let settings = Self.fakeHarnessSettings()
    harness.effectiveSettingsForWorkspace = { _ in settings }
    let continued = try start("continued")
    XCTAssertEqual(try ended(continued).status, .succeeded, "前提")
    harness.effectiveSettingsForWorkspace = withoutCodex
    return [
      ("a", { try self.start("new") }),
      (
        "b",
        {
          _ = try self.runner.rerun(continued, from: ["b"])
          pumpMain(until: { self.isConnecting }, "前提: 起動コマンドを待っている")
          nextTurn()
          return continued
        }
      ),
    ]
  }

  private var isConnecting: Bool {
    harness.hubRegistry.entries.values.contains {
      if case .starting(let hub) = $0 { hub.rootSession.process == .connecting } else { false }
    }
  }
}

extension JobRunnerTests {
  func testRelativeAgyJobUsesModelsFromItsOwnWorkingDirectory() throws {
    try checkConversationModels(first: "./bin/agy acp", second: "./bin/agy acp")
  }

  func testAgyJobUsesTheModelsOfItsDataDirectory() throws {
    let command =
      #"\#(ShellWord.quoted(TestScratch.caseDir.path))/bin/agy acp --gemini-dir "$PWD/.gemini""#
    try checkConversationModels(first: command, second: command)
  }

  func testAgyJobRetainsUnprobeableModelsAfterAnotherAdapterReportsModels() throws {
    let second = ShellWord.quoted(TestScratch.caseDir.path) + "/other/bin/agy acp"
    try checkConversationModels(first: "./bin/agy acp", second: second)
  }

  private func checkConversationModels(first: String, second: String) throws {
    try Support.stageBundledOrbeMcp()
    let root = TestScratch.caseDir
    let other = root.appendingPathComponent("other")
    let runtime = harness
    runtime.effectiveSettingsForWorkspace = { id in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = id == Self.workspace ? first : second
      return EffectiveSettings(layer)
    }
    defer { Support.shutdownAll(runtime.hubRegistry) }
    for dir in [root, other] {
      try HarnessAdapterTestSupport.makeExecutable(
        in: dir.appendingPathComponent("bin"), name: "agy",
        body: """
          #!/bin/sh
          case "$PWD" in */other) model=gemini-x ;; *) model=gemini-y ;; esac
          exec '\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model "$model"
          """)
    }
    func open(_ dir: URL, _ workspace: UUID) throws {
      _ = try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(
            cwd: dir.path, workspaceId: workspace, kind: .agy, model: "fake-small",
            launcher: runtime.makeAdapterLauncher {
              runtime.effectiveSettingsForWorkspace(workspace)
            }))
      }
    }
    openRunner()
    try register("named", steps: [Self.agent("a", "!say y", ["cli": "agy", "model": "gemini-y"])])
    for closed in [true, false] {
      try open(root, Self.workspace)
      try open(other, UUID())
      if closed { Support.shutdownAll(runtime.hubRegistry) }
      let run = try ended(start("named"))
      XCTAssertEqual(run.status, .succeeded, run.steps["a"]?.reason ?? "")
      XCTAssertEqual(run.result("a")?.output, "y")
    }
  }
}
