import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  private typealias Support = HarnessEngineTestSupport

  private nonisolated static func continuing(
    _ id: String, _ prompt: String, _ fields: JobFields = [:]
  ) -> JobFields {
    agent(id, prompt, ["continueFrom": "a", "dependsOn": ["a"]].merging(fields) { $1 })
  }

  private func messages(in conversation: UUID) throws -> [String] {
    try harness.conversationStore.loadConversation(id: conversation.uuidString)
      .sessions[0].entries.compactMap { if case .message(let text) = $0 { text } else { nil } }
  }

  func testAContinuingStepAddsToTheConversationOfItsSource() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try register(
      "job",
      steps: [
        Self.agent("a", "!say 1"), Self.continuing("b", "!say 2", ["approvalPolicy": "never"]),
      ])
    let id = try start("job")

    let run = try ended(id)

    XCTAssertEqual(run.status, .succeeded)
    let conversation = try XCTUnwrap(run.result("a")?.conversation)
    XCTAssertEqual(run.result("b")?.conversation, conversation)
    XCTAssertEqual(run.result("b")?.output, "2")
    XCTAssertEqual(
      try harness.conversationStore.loadConversation(id: conversation.uuidString).approvalPolicy,
      .never)

    _ = try runner.rerun(id, from: ["b"])
    XCTAssertEqual(try ended(id).status, .succeeded)
    XCTAssertEqual(try messages(in: conversation), ["1", "2", "2"])
  }

  func testAStepContinuesAConversationThatEndedOnAFullDisk() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    let gate = try CommandGate()
    try register(
      "job",
      steps: [
        Self.agent("a", "!permission deploy"), Self.continuing("b", "!say 2"),
        Self.shell("wait", gate.wait, ["dependsOn": ["b"]]),
        Self.continuing("c", "!say 3", ["dependsOn": ["wait"]]),
      ])
    let id = try start("job")
    awaitStatus(.waitingInput, id)
    let conversation = try XCTUnwrap(UUID(uuidString: self.conversation().conversationId))

    try withFullDisk(in: harnessConversationsFolder()) {
      let hub = try self.conversation()
      try hub.answer(
        inquiryId: XCTUnwrap(hub.currentInquiry).id, with: .permission(optionId: "allow"))
      pumpMain(
        until: { runner.runs[id]?.steps["wait"]?.status == .running }, timeout: 20,
        "空き容量が無いと、前のステップの会話を続けられない")
      let written = try XCTUnwrap(
        harness.conversationStore.database?.loadConversation(id: conversation.uuidString))
      XCTAssertFalse(
        written.sessions[0].entries.contains { if case .message = $0 { true } else { false } },
        "前提: 書けていない")
      XCTAssertEqual(try messages(in: conversation), ["permission: allow", "2"])
      XCTAssertTrue(harness.conversationStore.isJobConversation(conversation))
    }
    try gate.open()

    XCTAssertEqual(try ended(id).status, .succeeded)
    harness.conversationStore.close()
    let saved = HarnessConversationStore.open(pruneOnOpen: false)
    defer { saved.close() }
    let entries = try saved.loadConversation(id: conversation.uuidString).sessions[0].entries
    XCTAssertEqual(
      entries.compactMap { if case .message(let text) = $0 { text } else { nil } },
      ["permission: allow", "2", "3"])
    XCTAssertFalse(
      entries.contains { if case .cancelled = $0 { true } else { false } },
      "終わったステップを、中断されたものとして続けている")
  }

  func testAContinuingStepEndsWithTheAnswerInItsRewoundConversation() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try register(
      "job", steps: [Self.agent("a", "!say 1"), Self.continuing("b", "!say 2\n!hang")])
    let id = try start("job")
    pumpMain(
      until: {
        runner.runs[id]?.steps["b"]?.status == .running
          && harness.hubRegistry.activeHubs.first?.rootSession.turn != nil
      }, timeout: 20, "前提: 続きのステップで AI が動いている")
    let hub = try conversation()
    hub.interrupt()
    awaitStatus(.waitingInput, id)
    pumpMain(until: { hub.canRewind }, "前提: 会話を戻せる")
    let first = try XCTUnwrap(HarnessRewindPoint.all(in: hub.entries(forSession: "s1")).first)

    try Support.awaitMain { try await hub.rewind(to: first.entryIndex, sending: "!say 直した") }

    XCTAssertEqual(try ended(id).result("b")?.output, "直した")
  }

  func testStepsContinuingOneConversationTakeTurns() throws {
    try Support.stageBundledOrbeMcp()
    openRunner(isTimed: true)
    try register(
      "job",
      steps: [
        Self.agent("a", "!say 1"), Self.continuing("b", "!permission deploy"),
        Self.continuing("c", "!say 3", ["timeoutSeconds": 60]),
      ])
    let id = try start("job")
    awaitStatus(.waitingInput, id)
    clock.advance(by: 1000)
    XCTAssertTrue(holds(for: 0.3) { runner.runs[id]?.steps["c"]?.status == .running })
    XCTAssertEqual(
      try runner.conversationsToOpen(of: id).first?.step.step, "b", "同じ会話を使った a ではない")

    let hub = try conversation()
    try hub.answer(
      inquiryId: XCTUnwrap(hub.currentInquiry).id, with: .permission(optionId: "allow"))

    let run = try ended(id)
    XCTAssertEqual(run.status, .succeeded)
    XCTAssertEqual(
      try messages(in: XCTUnwrap(run.result("a")?.conversation)), ["1", "permission: allow", "3"])

    let cancelled = try start("job")
    awaitStatus(.waitingInput, cancelled)
    try runner.cancel(cancelled)
    XCTAssertEqual(try ended(cancelled).status, .cancelled, "順番を待っているステップも終わる")
    XCTAssertTrue(runner.isIdle)
  }

  func testAContinuingStepFailsWithoutItsFolder() throws {
    try Support.stageBundledOrbeMcp()
    let folder = TestScratch.caseDir.appendingPathComponent("worktree", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    folders[Self.workspace] = folder.path
    openRunner()
    try register(
      "job",
      steps: [
        Self.agent("a", "!say 1"), Self.continuing("b", "!permission deploy"),
        Self.continuing("c", "!say 3"),
      ])
    let id = try start("job")
    awaitStatus(.waitingInput, id)
    pumpMain(
      until: { runner.runs[id]?.steps["c"]?.status == .running }, timeout: 20, "前提: 順番を待つ")
    try FileManager.default.removeItem(at: folder)
    let hub = try conversation()
    try hub.answer(
      inquiryId: XCTUnwrap(hub.currentInquiry).id, with: .permission(optionId: "allow"))

    let reason = "the folder to run in does not exist: \(folder.path)"
    XCTAssertEqual(try ended(id).steps["c"]?.reason, reason)

    _ = try runner.rerun(id, from: ["c"])
    XCTAssertEqual(try ended(id).steps["c"]?.reason, reason)
  }

  func testAContinuingStepFailsRatherThanStartingOver() throws {
    try Support.stageBundledOrbeMcp()
    let models = StubHarnessModelProbeProvider()
    models.outcomes.set([
      .claude: .fetched(
        choice: HarnessModelChoice(
          configId: "model", currentValue: "fake-small",
          options: [HarnessACPSelectOption(value: "fake-large", name: "Large")]),
        origin: .acp)
    ])
    HarnessModelProbeProviderFactory.makeOverride = { models }
    openRunner()
    let gate = try CommandGate()
    try registerUnchecked(
      "none",
      steps: [
        Self.agent("a", "!say 1", ["agent": "none", "allowFailure": true]),
        Self.continuing("b", "!say 2", ["on": "failed"]),
      ])
    try register(
      "model",
      steps: [
        Self.agent("a", "!say 1", ["cli": "claude", "model": "fake-large"]),
        Self.shell("wait", gate.wait, ["dependsOn": ["a"]]),
        Self.continuing("b", "!say 2", ["dependsOn": ["wait"]]),
      ])

    XCTAssertEqual(
      try ended(start("none")).steps["b"]?.reason,
      "continueFrom: step \"a\" has no conversation to continue")

    let id = try start("model")
    pumpMain(until: { runner.runs[id]?.steps["wait"]?.status == .running }, timeout: 20, "前提")
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandClaude] =
      "'\(HarnessTestSupport.fakeACPPath)' --reject-model fake-large"
    let settings = EffectiveSettings(layer)
    harness.effectiveSettingsForWorkspace = { _ in settings }
    try gate.open()

    let run = try ended(id)
    XCTAssertEqual(run.steps["b"]?.status, .failed)
    XCTAssertTrue(
      run.steps["b"]?.reason?.contains("fake-large") == true, run.steps["b"]?.reason ?? "")
  }
}
