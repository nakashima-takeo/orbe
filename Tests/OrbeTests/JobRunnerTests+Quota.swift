import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  private typealias Support = HarnessEngineTestSupport

  private func setQuota(_ kind: HarnessAgentKind, usedPercent: Int) {
    let pool = HarnessFallbackFixtures.pool(
      kind == .codex ? HarnessQuotaPool.codexBasePoolId : "plan", fiveHour: usedPercent,
      resetsIn: nil)
    let usage = harness.usageStore
    usage.store(
      usage.quota(for: kind), state: .loaded, pools: [pool], updatedAt: Date(), overage: nil)
  }

  func prioritize(_ kinds: HarnessAgentKind...) throws {
    try harness.configStore.setGlobalFallbackPriority(kinds.map { Support.fake($0) })
  }

  func cli(of run: JobRun, _ step: String) throws -> HarnessAgentKind {
    let conversation = try XCTUnwrap(run.result(step)?.conversation)
    return try harness.conversationStore.loadConversation(id: conversation.uuidString)
      .sessions[0].kind
  }

  func testAnAgentStepStartsOnceTheQuotaRecoversUnlessItNamesItsCLI() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try prioritize(.codex, .claude)
    for kind in [HarnessAgentKind.codex, .claude] { setQuota(kind, usedPercent: 100) }
    try register("any", steps: [Self.agent("a", "!say 回復後")])
    harness.hubRegistry.commitModelCache(
      kind: .codex,
      choice: HarnessModelChoice(
        configId: "model", currentValue: "fake-small",
        options: [HarnessACPSelectOption(value: "fake-small", name: "Small")]),
      origin: .acp, source: harness.probeSource(for: .codex, workspaceId: Self.workspace))

    let named: [JobFields] = [["cli": "codex"], ["cli": "codex", "model": "fake-small"]]
    for (index, fields) in named.enumerated() {
      try register("named\(index)", steps: [Self.agent("a", "!say x", fields)])
      let run = try ended(start("named\(index)"))
      XCTAssertEqual(run.status, .failed, "\(fields)")
      let reason = run.steps["a"]?.reason ?? ""
      XCTAssertEqual(
        reason, "codex/fake-small cannot be used: the 5h quota is used up", "\(fields)")
    }

    let id = try start("any")
    let hub = try conversation()
    pumpMain(until: { hub.rootSession.recoveryWait != nil }, timeout: 20, "枠の回復を待たない")
    XCTAssertEqual(runner.runs[id]?.status, .running)
    XCTAssertEqual(runner.quotaWaits(of: id), ["a": "waiting for quota to recover"])

    setQuota(.codex, usedPercent: 10)
    XCTAssertEqual(try ended(id).result("a")?.output, "回復後")
    XCTAssertEqual(runner.quotaWaits(of: id), [:])
  }

  private func holdStart(of kind: HarnessAgentKind) throws {
    let gate = try CommandGate()
    let cli = TestScratch.caseDir.appendingPathComponent("held-cli")
    try ExtensionCatalogFixture.executable(at: cli, gate.wait)
    var layer = Self.fakeHarnessSettings().layer
    layer[SettingKeys.harnessAdapterCommand(for: kind)] = "'\(cli.path)'"
    let settings = EffectiveSettings(layer)
    harness.effectiveSettingsForWorkspace = { _ in settings }
    addTeardownBlock { withExtendedLifetime(gate) {} }
  }

  private func interruptWhileSwitchingCLI(
    _ hub: HarnessHub, _ run: UUID, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    pumpMain(
      until: { hub.isParentHandoffInProgress }, timeout: 20, "前提: CLI を切り替えている", file: file,
      line: line)

    _ = hub.interrupt()

    awaitStatus(.waitingInput, run, file: file, line: line)
    setQuota(.claude, usedPercent: 10)
    hub.submitHuman("!say 直した")
    XCTAssertEqual(
      try ended(run, file: file, line: line).result("a")?.output, "直した", file: file, line: line)
  }

  func testAnAgentInterruptedBeforeItReceivesAnAnswerWaitsForTheNextInput() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try prioritize(.claude, .codex)
    try holdStart(of: .codex)
    let question: [String: Any] = [
      "question": "どちらにしますか", "header": "選択", "multiSelect": false,
      "options": [["label": "A", "description": ""], ["label": "B", "description": ""]],
    ]
    let ask = try Support.toolLine("AskUserQuestion", ["questions": [question]])
    try register("job", steps: [Self.agent("a", "\(ask)\n!say 途中")])
    let id = try start("job")
    let hub = try conversation()
    awaitStatus(.waitingInput, id)
    pumpMain(until: { hub.rootSession.turn == nil }, "前提: 親のターンが終わっている")

    setQuota(.claude, usedPercent: 100)
    try hub.answer(
      inquiryId: XCTUnwrap(hub.currentInquiry).id, with: .question(answers: ["A"]))

    try interruptWhileSwitchingCLI(hub, id)
  }

  func testAnAgentInterruptedBeforeItReceivesAReportWaitsForTheNextInput() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try prioritize(.claude, .codex)
    try holdStart(of: .codex)
    let child = try Support.toolLine("Agent", ["prompt": "!say 子の報告"])
    try register("job", steps: [Self.agent("a", "\(child)\n!permission wait\n!say 途中")])
    let id = try start("job")
    let hub = try conversation()
    awaitStatus(.waitingInput, id)
    pumpMain(
      until: { !hub.rootSession.nonNoticeInboxDeliveries().isEmpty }, timeout: 20, "前提: 子が報告している")
    XCTAssertNotNil(hub.rootSession.turn, "前提: 親のターンの途中")

    setQuota(.claude, usedPercent: 100)
    try hub.answer(
      inquiryId: XCTUnwrap(hub.currentInquiry).id, with: .permission(optionId: "allow"))

    try interruptWhileSwitchingCLI(hub, id)
  }

  func testAnotherCLITakesOverAnExhaustedAgentUnlessTheStepNamesItsCLI() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try prioritize(.claude, .codex)
    let prompt = "!prompt-error-on claude/fake-small -32003 {}\n!say 続き"
    try register("any", steps: [Self.agent("a", prompt, ["interactionPolicy": "fail"])])
    try register("named", steps: [Self.agent("a", prompt, ["cli": "claude"])])
    try register(
      "continued",
      steps: [
        Self.agent("a", "!say 1", ["cli": "claude"]),
        Self.agent("b", "!say 2", ["continueFrom": "a", "dependsOn": ["a"]]),
      ])

    let any = try ended(start("any"))
    XCTAssertEqual(any.result("a")?.output, "続き")
    XCTAssertEqual(try cli(of: any, "a"), .codex)

    let named = try ended(start("named"))
    XCTAssertEqual(named.status, .failed)
    XCTAssertEqual(try cli(of: named, "a"), .claude)

    let id = try start("continued")
    XCTAssertEqual(try ended(id).status, .succeeded)
    setQuota(.claude, usedPercent: 100)
    _ = try runner.rerun(id, from: ["b"])
    let continued = try ended(id)
    XCTAssertEqual(continued.steps["b"]?.status, .failed)
    XCTAssertEqual(
      continued.steps["b"]?.reason, "claude/fake-small cannot be used: the 5h quota is used up")
    XCTAssertEqual(try cli(of: continued, "b"), .claude)
  }

  func testUnprobeableAgyManualRetryLimitFailsJobsImmediatelyWithEnglishReasons() throws {
    try Support.stageBundledOrbeMcp()
    let usage = StubHarnessUsageProvider()
    usage.outcomes.set([.agy: .failed])
    HarnessUsageProviderFactory.makeOverride = { usage }
    var layer = Self.fakeHarnessSettings().layer
    layer[SettingKeys.harnessAdapterCommandAgy] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model gemini-pro"
    let settings = EffectiveSettings(layer)
    harness.effectiveSettingsForWorkspace = { _ in settings }
    openRunner()
    try harness.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])

    let manualReason = L10n.string(.harnessExhaustedReasonManualRetry, .en)
    try register("mid-any", steps: [Self.agent("a", #"!prompt-error -32003 {"poolId":"gemini"}"#)])
    let midAny = try ended(start("mid-any"))
    XCTAssertEqual(midAny.status, .failed)
    XCTAssertEqual(
      midAny.steps["a"]?.reason,
      "no candidate of the fallback priority can be used\nagy/gemini-pro cannot be used: \(manualReason)"
    )

    try register("pre-any", steps: [Self.agent("a", "!say pre")])
    let preAny = try ended(start("pre-any"))
    XCTAssertEqual(preAny.status, .failed)
    XCTAssertEqual(
      preAny.steps["a"]?.reason,
      "no candidate of the fallback priority can be used agy/gemini-pro cannot be used: \(manualReason)"
    )

    try register("pre-named", steps: [Self.agent("a", "!say pre", ["cli": "agy"])])
    let preNamed = try ended(start("pre-named"))
    XCTAssertEqual(preNamed.status, .failed)
    XCTAssertEqual(preNamed.steps["a"]?.reason, "agy/gemini-pro cannot be used: \(manualReason)")
  }

  func testCancellingAJobDuringModelProbeStopsPreparationWithoutReprobing() throws {
    try Support.stageBundledOrbeMcp()
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    let gate = AsyncGate()
    defer { gate.release() }
    models.gates.set([gate])
    var agyCommand = "A=1 '\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy"
    harness.effectiveSettingsForWorkspace = { _ in
      var layer = Self.fakeHarnessSettings().layer
      layer[SettingKeys.harnessAdapterCommandAgy] = agyCommand
      return EffectiveSettings(layer)
    }
    openRunner()
    try register(
      "cancel-probe",
      steps: [
        Self.agent("a", "!say x", ["cli": "agy", "model": "gemini-x", "effort": "low"])
      ])
    let run = try start("cancel-probe")
    pumpMain(until: { gate.hasEntered }, "モデル候補の取得開始")
    try runner.cancel(run)
    agyCommand = "A=2 '\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy"
    harness.invalidateAdapterConfiguration(
      for: .agy, scope: .workspace(Self.workspace, affectsFront: false))
    gate.release()

    XCTAssertEqual(try ended(run).status, .cancelled)
    pumpMain(until: { !harness.modelProbeStore.hasActiveProbes }, "モデル候補プローブの完了")
    XCTAssertTrue(holds(for: 0.2) { models.calls.get().count == 1 })
  }

  func testJobModelProbeCountsTowardTimeoutSeconds() throws {
    try Support.stageBundledOrbeMcp()
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    let gate = AsyncGate()
    defer { gate.release() }
    models.gates.set([gate])
    var layer = Self.fakeHarnessSettings().layer
    layer[SettingKeys.harnessAdapterCommandAgy] =
      "'\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy"
    let settings = EffectiveSettings(layer)
    harness.effectiveSettingsForWorkspace = { _ in settings }
    openRunner(isTimed: true)
    try register(
      "probe-timeout",
      steps: [
        Self.agent(
          "a", "!say x",
          ["cli": "agy", "model": "gemini-x", "effort": "low", "timeoutSeconds": 60])
      ])
    let run = try start("probe-timeout")
    pumpMain(until: { gate.hasEntered }, "モデル候補プローブの開始")

    try pass(60, "モデル候補取得中のタイムアウト")
    let finished = try ended(run)
    XCTAssertEqual(finished.status, .failed)
    XCTAssertEqual(finished.steps["a"]?.reason, "timed out after 60 s")
    XCTAssertFalse(harness.hubRegistry.hasAnyLiveEntries)
    gate.release()
    pumpMain(until: { !harness.modelProbeStore.hasActiveProbes }, "モデル候補プローブの終了")
    XCTAssertEqual(models.calls.get().count, 1)
  }

  func testEmptyPriorityChainJobRejectsManualRetryRequiredAgyBeforeLaunch() throws {
    try Support.stageBundledOrbeMcp()
    let usage = StubHarnessUsageProvider()
    usage.outcomes.set([.agy: .failed])
    HarnessUsageProviderFactory.makeOverride = { usage }
    let log = HarnessPromptLog()
    var layer = Self.fakeHarnessSettings().layer
    layer[SettingKeys.harnessAdapterCommandAgy] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model gemini-pro "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let settings = EffectiveSettings(layer)
    harness.effectiveSettingsForWorkspace = { _ in settings }
    openRunner()
    try harness.configStore.setGlobalFallbackPriority([])
    try harness.configStore.recordManualSelection(kind: .agy, model: "gemini-pro")
    let adapter = try harness.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(folders[Self.workspace]!)
    harness.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    try register("empty-any", steps: [Self.agent("a", "!say pre")])
    let run = try ended(start("empty-any"))
    XCTAssertEqual(run.status, .failed)
    XCTAssertEqual(
      run.steps["a"]?.reason,
      "agy/gemini-pro cannot be used: \(L10n.string(.harnessExhaustedReasonManualRetry, .en))")
    XCTAssertNil(run.result("a")?.conversation)
    XCTAssertTrue(log.texts.isEmpty)
  }

  func testJobModelProbeConvergesWhenRepeatedlyInvalidated() throws {
    try Support.stageBundledOrbeMcp()
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    let gates = (0..<(HarnessFallbackResolver.maxInvalidatedModelProbeRetries + 1)).map { _ in
      AsyncGate()
    }
    defer { for gate in gates { gate.release() } }
    models.gates.set(gates)
    var version = 0
    harness.effectiveSettingsForWorkspace = { _ in
      var layer = Self.fakeHarnessSettings().layer
      layer[SettingKeys.harnessAdapterCommandAgy] =
        "V=\(version) '\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy"
      return EffectiveSettings(layer)
    }
    openRunner()
    try register(
      "loop-probe",
      steps: [
        Self.agent("a", "!say x", ["cli": "agy", "model": "gemini-x", "effort": "low"])
      ])
    let run = try start("loop-probe")
    for gate in gates {
      pumpMain(until: { gate.hasEntered }, "再プローブの開始")
      version += 1
      harness.invalidateAdapterConfiguration(
        for: .agy, scope: .workspace(Self.workspace, affectsFront: false))
      gate.release()
    }
    let finished = try ended(run)
    XCTAssertEqual(finished.status, .failed)
    XCTAssertEqual(
      models.calls.get().count, HarnessFallbackResolver.maxInvalidatedModelProbeRetries + 1)
    XCTAssertEqual(
      finished.steps["a"]?.reason,
      "could not read the models of agy to check \"gemini-x\": \(HarnessMessages.modelProbeCancelled)"
    )
  }
}
