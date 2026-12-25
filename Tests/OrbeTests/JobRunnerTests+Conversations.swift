import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  private typealias Support = HarnessEngineTestSupport

  nonisolated static func agent(
    _ id: String, _ prompt: String, _ fields: JobFields = [:]
  ) -> JobFields {
    ["id": id, "kind": "harness", "prompt": prompt].merging(fields) { $1 }
  }

  func conversation(
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> HarnessHub {
    pumpMain(
      until: { !harness.hubRegistry.activeHubs.isEmpty }, timeout: 20, "会話が開かない", file: file,
      line: line)
    return try XCTUnwrap(harness.hubRegistry.activeHubs.first, file: file, line: line)
  }

  func awaitStatus(
    _ status: JobRunStatus, _ run: UUID, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: { runner.runs[run]?.status == status }, timeout: 20, "\(status) にならない", file: file,
      line: line)
  }

  func testAnAgentStepHandsItsFinalMessageToLaterSteps() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try register(
      "job", ["params": ["name": ["type": "string"]]],
      steps: [
        Self.agent("a", "!say 途中\n!ran build\n!say {\"to\":\"{{params.name}}\"}"),
        Self.shell(
          "b", "echo \"$TO\"", ["env": ["TO": "{{steps.a.json.to}}"], "dependsOn": ["a"]]),
      ])

    let id = try start("job", ["name": .string("main")])
    let hub = try conversation()
    let process = try XCTUnwrap(hub.rootSession.connection).process.pid
    XCTAssertEqual(
      try runner.store.openAttempts().flatMap(\.processGroups), [process],
      "Orbe が強制終了した後の起動で、残ったプロセスを止められない")
    let run = try ended(id)

    XCTAssertEqual(run.status, .succeeded)
    XCTAssertEqual(run.steps["b"]?.state.result?.output, "main")
    let conversation = try XCTUnwrap(run.steps["a"]?.state.result?.conversation)
    XCTAssertEqual(
      try harness.conversationStore.loadConversation(id: conversation.uuidString).origin, .job)
    let environment = try HarnessTestSupport.readJSON(atPath: path("agent-env.json"))
    XCTAssertEqual(
      environment["ORBE_JOB_ARTIFACTS"], .string(try runner.store.artifacts(of: id).path))
    XCTAssertEqual(environment["ORBE_JOB_WORKSPACE"], .string(Self.workspace.uuidString))
    XCTAssertTrue(HarnessTestSupport.isProcessGone(process))
    XCTAssertFalse(harness.hubRegistry.isHeldByJob(conversationId: conversation.uuidString))
  }

  func testAnAgentStepFailsInAnUntrustedFolderWithTheWaysToTrustIt() throws {
    let library = try TempGitRepo(name: "library")
    try ExtensionCatalogFixture.roles(
      in: library.dir.appendingPathComponent(".orbe"), #"{"fixer": {"description": "x"}}"#)
    openRunner()
    harness.configStore.workspaceRoots = { [] }
    folders[Self.workspace] = library.root
    try registerUnchecked("job", steps: [Self.agent("a", "!say x", ["role": "fixer"])])

    let run = try ended(start("job"))

    XCTAssertEqual(run.status, .failed)
    let root = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: library.root)).worktreeRoot
    XCTAssertEqual(
      run.steps["a"]?.reason,
      "the folder to run in is not trusted: \(root) (to trust it, start a harness conversation "
        + "there and confirm, or use Settings > Harness > Repository Trust)")
    XCTAssertFalse(harness.hubRegistry.hasAnyLiveEntries)
  }

  func testAnAgentIsGivenOnlyTheConnectionToItsOwnOrbe() throws {
    try Support.stageBundledOrbeMcp()
    let markers = OrbeRuntimeEnv.markerNames + OrbeRuntimeEnv.inheritedSessionMarkers
    TestEnvironment.set(Dictionary(uniqueKeysWithValues: markers.map { ($0, "parent") }))
    openRunner()
    try register("job", steps: [Self.agent("a", "!say x")])

    XCTAssertEqual(try ended(start("job")).status, .succeeded)

    let environment = try XCTUnwrap(
      HarnessTestSupport.readJSON(atPath: path("agent-env.json")).objectValue)
    XCTAssertEqual(environment.keys.filter(markers.contains), ["ORBE_SOCK"])
    XCTAssertEqual(environment["ORBE_SOCK"], .string(ControlServer.shared.socketPath))
    let bundled = try XCTUnwrap(OrbeRuntimeEnv.bundledBinDir)
    let login = ShellPATH.shared.value(wait: .settled)
    XCTAssertEqual(environment["PATH"], .string("\(bundled):\(login)"))
  }

  func testAnAgentUsesTheRoleAndSkillNamedByItsStep() throws {
    try Support.stageBundledOrbeMcp()
    try ExtensionCatalogFixture.roles(
      in: HomeFolder.url, #"{"reviewer": {"description": "x", "instructions": "x"}}"#)
    try ExtensionCatalogFixture.skill(in: HomeFolder.url, "check", body: "スキルの本文")
    openRunner()
    try harness.configStore.setRoleFallbackPriority(
      [Support.fake(.codex)], for: "reviewer", scope: .global)
    try registerUnchecked(
      "named", steps: [Self.agent("a", "!echo", ["role": "reviewer", "skill": "check"])])
    try register("plain", steps: [Self.agent("a", "/check\n!echo")])

    let named = try XCTUnwrap(ended(start("named")).result("a"))
    let session = try harness.conversationStore.loadConversation(
      id: XCTUnwrap(named.conversation).uuidString
    ).sessions[0]
    XCTAssertEqual(session.role, "reviewer")
    XCTAssertEqual(session.kind, .codex)
    XCTAssertTrue(named.output?.contains("スキルの本文") == true, named.output ?? "")
    let plain = try XCTUnwrap(ended(start("plain")).result("a")?.output)
    XCTAssertTrue(plain.hasPrefix("<<<ORBE_DELIVERY kind=\"human\""), "CLI のコマンドになる: \(plain)")
    XCTAssertTrue(plain.contains("\n/check\n!echo\n"), plain)
  }

  func testAnAgentStepThatCannotFinishFailsWithTheReason() throws {
    try Support.stageBundledOrbeMcp()
    let models = StubHarnessModelProbeProvider()
    models.outcomes.set([
      .claude: .fetched(
        choice: HarnessModelChoice(
          configId: "model", currentValue: "m1",
          options: [HarnessACPSelectOption(value: "m1", name: "M1")]),
        origin: .acp)
    ])
    HarnessModelProbeProviderFactory.makeOverride = { models }
    openRunner()
    let cases: [(JobFields, String)] = [
      (Self.agent("a", "!say x", ["role": "none"]), "role: "),
      (Self.agent("a", "!say x", ["skill": "none"]), "skill: "),
      (Self.agent("a", "!say x", ["cli": "claude", "model": "none"]), "\"none\" is not a model"),
      (Self.agent("a", "{{params.blank}}"), "prompt: "),
      (Self.agent("a", "!say 途中\n!stop refusal"), "refusal"),
      (Self.agent("a", "!crash 3 broken"), "3"),
    ]
    for (index, (step, reason)) in cases.enumerated() {
      let params: JobFields = ["blank": ["type": "string", "default": " \n"]]
      try registerUnchecked("job\(index)", ["params": params], steps: [step])

      let run = try ended(start("job\(index)"))

      XCTAssertEqual(run.status, .failed, reason)
      let actual = run.steps["a"]?.reason ?? ""
      XCTAssertTrue(actual.contains(reason), "\(reason): \(actual)")
    }
  }

  func testTheTimeLimitStopsWhileTheAgentWaitsForAnAnswer() throws {
    try Support.stageBundledOrbeMcp()
    openRunner(isTimed: true)
    try register(
      "job", steps: [Self.agent("a", "!permission deploy\n!hang", ["timeoutSeconds": 60])])
    let id = try start("job")
    let hub = try conversation()
    clock.advance(by: 20)
    awaitStatus(.waitingInput, id)
    clock.advance(by: 1000)
    XCTAssertTrue(holds(for: 0.3) { runner.runs[id]?.status == .waitingInput })

    let inquiry = try XCTUnwrap(hub.currentInquiry)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))

    awaitStatus(.running, id)
    pumpMain(
      until: { hub.rootSession.transcript.finalMessage() == "permission: allow" }, "前提: AI の発言が届く")
    try pass(40, "残りの時間での打ち切り")
    let run = try ended(id)
    XCTAssertEqual(run.steps["a"]?.reason, "timed out after 60 s")
    XCTAssertEqual(run.steps["a"]?.state.result?.output, "permission: allow", "その回の発言は残る")
  }

  func testAnUnansweredAgentFailsAsItsPolicySays() throws {
    try Support.stageBundledOrbeMcp()
    openRunner(isTimed: true)
    try register(
      "wait", steps: [Self.agent("a", "!permission deploy", ["interactionTimeoutSeconds": 30])])
    try register(
      "fail", ["harness": ["interactionPolicy": "fail"]],
      steps: [Self.agent("a", "!permission deploy")])

    let waiting = try start("wait")
    awaitStatus(.waitingInput, waiting)
    try pass(30, "確認待ちの上限")
    XCTAssertEqual(try ended(waiting).steps["a"]?.reason, "no answer for 30 s")
    XCTAssertEqual(
      try ended(start("fail")).steps["a"]?.reason,
      "the agent needs an answer, and interactionPolicy is fail")
  }

  func testPoliciesComeFromTheStepThenTheJobThenTheSettings() throws {
    try Support.stageBundledOrbeMcp()
    var layer = harness.effectiveSettingsForWorkspace(Self.workspace).layer
    layer[SettingKeys.jobDefaultApprovalPolicy] = .never
    layer[SettingKeys.jobDefaultInteractionPolicy] = .fail
    let settings = EffectiveSettings(layer)
    harness.effectiveSettingsForWorkspace = { _ in settings }
    openRunner()
    let ask: JobFields = ["harness": ["approvalPolicy": "ask"]]
    try register("settings", steps: [Self.agent("a", "!permission deploy")])
    try register("job", ask, steps: [Self.agent("a", "!permission deploy")])
    try register(
      "step", ask, steps: [Self.agent("a", "!permission deploy", ["approvalPolicy": "never"])])

    XCTAssertEqual(try ended(start("settings")).status, .succeeded)
    XCTAssertEqual(
      try ended(start("job")).steps["a"]?.reason,
      "the agent needs an answer, and interactionPolicy is fail")
    XCTAssertEqual(try ended(start("step")).status, .succeeded)
  }

  func testAWaitDoesNotReturnTheConfirmationThatIsBeingStopped() throws {
    try Support.stageBundledOrbeMcp()
    openRunner(isTimed: true)
    try register(
      "job", steps: [Self.agent("a", "!permission deploy", ["interactionTimeoutSeconds": 30])])
    let ends: [(JobRunStatus, (UUID) throws -> Void)] = [
      (.cancelled, { try self.runner.cancel($0) }),
      (.failed, { _ in try self.pass(30, "確認待ちの上限") }),
    ]
    for (status, end) in ends {
      var endedWaits: [ConversationWait] = []
      runner.onWaitEnded = { endedWaits.append($0) }
      let id = try start("job")
      awaitStatus(.waitingInput, id)
      let wait = try XCTUnwrap(runner.waitNotices.first?.wait)

      try end(id)
      awaitStatus(.running, id)
      XCTAssertEqual(endedWaits, [wait])
      XCTAssertNil(runner.waitNotices.first)
      var returned: JobRunStatus?
      try runner.wait(for: id, seconds: 3600) { _ in returned = try? self.stored(id).status }

      XCTAssertEqual(try ended(id).status, status)
      XCTAssertEqual(returned, status)
    }
  }

  func testAnInterruptedAgentWaitsForTheNextInput() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    for policy in ["wait", "fail"] {
      try register(
        "job", steps: [Self.agent("a", "!say 最初\n!hang", ["interactionPolicy": policy])])
      let id = try start("job")
      let hub = try conversation()
      pumpMain(until: { hub.rootSession.turn != nil }, "前提: AI が動いている")

      _ = hub.interrupt()

      awaitStatus(.waitingInput, id)
      hub.submitHuman("!say 直した")
      XCTAssertEqual(try ended(id).steps["a"]?.state.result?.output, "直した", policy)
    }
  }

  func testAnInterruptedAgentFailsAtItsLimitWhateverItsPolicy() throws {
    try Support.stageBundledOrbeMcp()
    openRunner(isTimed: true)
    let fail: JobFields = ["interactionPolicy": "fail"]
    let limit: JobFields = ["interactionTimeoutSeconds": 30]
    let cases: [(JobFields, JobFields)] = [
      ([:], fail.merging(limit) { $1 }), (["harness": fail], limit),
    ]
    for (job, step) in cases {
      try register("job", job, steps: [Self.agent("a", "!hang", step)])
      let id = try start("job")
      let hub = try conversation()
      pumpMain(until: { hub.rootSession.turn != nil }, "前提: AI が動いている")

      _ = hub.interrupt()

      awaitStatus(.waitingInput, id)
      try pass(30, "確認待ちの上限")
      XCTAssertEqual(try ended(id).steps["a"]?.reason, "no answer for 30 s")
    }
  }

  func testAStepLastsUntilItsChildAgentsEnd() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try register("job", steps: [Self.agent("a", #"!tool Agent {"prompt":"!permission deploy"}"#)])
    let id = try start("job")
    let hub = try conversation()
    awaitStatus(.waitingInput, id)
    pumpMain(until: { hub.rootSession.turn == nil }, "前提: 親のターンが終わっている")
    let inquiry = try XCTUnwrap(hub.currentInquiry)
    XCTAssertNotEqual(inquiry.sessionId, hub.rootSession.id, "前提: 子が許可を求めている")

    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))

    XCTAssertEqual(try ended(id).status, .succeeded)
  }

  func testTheNextStepWaitsForTheHooksOfTheConversation() throws {
    try Support.stageBundledOrbeMcp()
    let gate = try CommandGate()
    try ExtensionCatalogFixture.executable(
      at: HomeFolder.url.appendingPathComponent("bin/hook"),
      "\(record("$$", in: "hook")); \(gate.wait)")
    try ExtensionCatalogFixture.hooks(
      in: HomeFolder.url, #"{"hooks": {"SessionEnd": [{"command": "bin/hook"}]}}"#)
    openRunner()
    try register(
      "job", steps: [Self.agent("a", "!say x"), Self.shell("b", "true", ["dependsOn": ["a"]])])
    let id = try start("job")
    awaitFile("hook")
    pumpMain(until: { !harness.hubRegistry.hasAnyLiveEntries }, "前提: 会話が止まっている")

    XCTAssertTrue(
      holds(for: 0.3) { runner.runs[id]?.steps["a"]?.status == .running }, "フックの途中でステップが終わっている")

    try gate.open()
    XCTAssertEqual(try ended(id).status, .succeeded)
  }

  func testCancellingAndQuittingStopTheConversation() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try register("job", steps: [Self.agent("a", "!hang")])
    let registry = harness.hubRegistry
    let moments: [(String, () -> Bool)] = [
      ("開く前", { registry.openConversationIds.isEmpty }),
      ("開いている途中", { !registry.openConversationIds.isEmpty && registry.activeHubs.isEmpty }),
      ("動いている間", { registry.activeHubs.first?.rootSession.turn != nil }),
    ]
    for (moment, hasCome) in moments {
      let id = try start("job")
      pumpMain(until: hasCome, "前提: \(moment)")

      try runner.cancel(id)

      XCTAssertEqual(try ended(id).status, .cancelled, moment)
      XCTAssertFalse(registry.hasAnyLiveEntries, moment)
    }

    let id = try start("job")
    let process = try XCTUnwrap(conversation().rootSession.connection).process.pid
    let stopped = try XCTUnwrap(runner.beginShutdown())
    Support.awaitMainVoid { await stopped.value }

    XCTAssertEqual(try stored(id).status, .cancelled)
    XCTAssertTrue(HarnessTestSupport.isProcessGone(process))
  }
}
