import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class JobConversationTabTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport
  var wc: WindowController!
  var runner: JobRunner!
  lazy var folder = TestScratch.caseDir.path

  override func setUpWithError() throws {
    try super.setUpWithError()
    try Support.stageBundledOrbeMcp()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    let window = OrbeWindowFake()
    window.isKey = true
    wc = WindowController(window: window)
    JobRunnerTests.useFakeCLIs(in: wc.session)
    wc.harnessConfigStore.workspaceRoots = { [unowned self] in [folder] }
    runner = makeRunner()
    wc.session.connectJobs(runner)
    wc.session.attention.connect(runner)
    var isReady = false
    runner.whenReady { isReady = true }
    pumpMain(until: { isReady }, "ジョブを操作できるようにならない")
  }

  override func tearDown() {
    runner.closeAndStop()
    pumpMain(until: { runner.isIdle }, timeout: 20, "会話が残っている")
    wc.session.finalizeHarnessForTermination()
    wc.session.flushSave()
    (runner, wc) = (nil, nil)
    super.tearDown()
  }

  func testAWaitingConversationIsAnsweredInItsTab() throws {
    let question: [String: Any] = [
      "question": "どちらにしますか", "header": "選択", "multiSelect": false,
      "options": [["label": "A", "description": ""], ["label": "B", "description": ""]],
    ]
    let others = wc.current.tabs.count
    let id = try start(
      Support.toolLine("AskUserQuestion", ["questions": [question, question]]))
    let transient = try awaitJobPill()
    let notice = try XCTUnwrap(transient.jobNotice)
    let wait = try XCTUnwrap(notice.wait)
    let conversation = wait.conversation
    wc.harnessConversationStore.scheduleComposerDraftSave(
      "draft", scope: .conversation(conversation))

    wc.openConversation(of: notice)
    wc.openConversation(of: notice)

    let tab = try XCTUnwrap(wc.store.tab(forHarnessConversationId: conversation))
    XCTAssertEqual(wc.current.tabs.count, others + 1, "同じ会話のタブは 1 枚")
    XCTAssertTrue(wc.visibleTab === tab)
    XCTAssertEqual(tab.agentState, "waiting", "タブ自身の印は出す")
    wc.flushChrome()
    wc.session.attention.refresh()
    XCTAssertEqual(
      wc.statusModel.strip.segments.map(\.isJob), [false, true], "ジョブのタブとして右端に並ぶ")
    XCTAssertEqual(wc.attentionStore.rows.map(\.source), [.job(wait)])
    XCTAssertEqual(AgentRollup.grandTotal(of: wc.workspaces, adding: []), [:])
    let (dock, inquiry) = try inquiryDock(of: tab)
    dock.selectSingleOption(at: 1, focusOtherIfSelected: false)

    wc.closeTab(tab)

    XCTAssertNil(wc.window.attachedSheet, "ジョブは続くので、確認しない")
    XCTAssertFalse(wc.store.containsHarnessConversation(conversation))
    XCTAssertEqual(runner.runs[id]?.status, .waitingInput)
    let response = try wc.session.controlOpenConversation(runner.conversationsToOpen(of: id)).get()
    XCTAssertEqual(response["conversationId"] as? String, conversation.uuidString)
    let reopened = try XCTUnwrap(wc.visibleTab)
    XCTAssertEqual(reopened.id, response["tabId"] as? Int)
    let body = try XCTUnwrap(reopened.harnessBody)
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    XCTAssertEqual(stream.composer.draft, "draft")
    XCTAssertTrue(stream.isComposerExpandedDuringInquiry)
    XCTAssertEqual(
      try inquiryDock(of: reopened).dock.questionDraft(for: inquiry, count: 2).items[0]
        .selectedOptionIndex, 1, "選びかけの答えが残る")

    guard case .live(let hub) = body.binding else { return XCTFail("つながっていない") }
    try hub.answer(inquiryId: inquiry, with: .question(answers: ["A", "B"]))

    try awaitRun(id)
    XCTAssertEqual(try runner.store.run(id)?.run.get().status, .succeeded)
    XCTAssertEqual(wc.attentionStore.transient?.retracted, true, "答えたら、知らせを取り下げる")
  }

  func testATabWaitsBetweenStepsAndTakesOverAfterTheRun() throws {
    let gate = try CommandGate()
    let id = try start(steps: [
      JobRunnerTests.agent("a", "!permission first"),
      JobRunnerTests.shell("wait", gate.wait, ["dependsOn": ["a"]]),
      JobRunnerTests.agent(
        "b", "!permission second", ["continueFrom": "a", "dependsOn": ["wait"]]),
    ])
    wc.openConversation(of: try XCTUnwrap(awaitJobPill().jobNotice))
    let tab = try XCTUnwrap(wc.visibleTab)
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    XCTAssertEqual(body.conversationTitle, "!permission first", "指示文が会話の名前になる")
    try allow(in: body)

    pumpMain(
      until: { runner.runs[id]?.steps["wait"]?.status == .running }, timeout: 20, "前のステップが終わらない")
    wc.session.retryHarnessConnect(for: tab)

    XCTAssertTrue(body.isAwaitingJob, "\(body.binding)")
    XCTAssertFalse(body.isConnecting)
    XCTAssertFalse(stream.canCompose)
    XCTAssertEqual(stream.displayedBanner?.message, .key(.harnessBannerAwaitingJob))
    XCTAssertFalse(stream.displayedItems.isEmpty, "履歴は読める")

    try gate.open()
    pumpMain(until: { body.isHeldByJob }, timeout: 20, "次のステップの会話につながらない")
    try allow(in: body)
    try awaitRun(id)

    XCTAssertEqual(try runner.store.run(id)?.run.get().status, .succeeded)
    XCTAssertTrue(wc.visibleTab === tab)
    XCTAssertEqual(try tabHub(of: body).owner, .tab)
    XCTAssertTrue(stream.canCompose)
    XCTAssertNil(stream.displayedBanner)
    let environment = try HarnessTestSupport.readJSON(
      atPath: TestScratch.caseDir.appendingPathComponent("agent-env.json").path)
    XCTAssertEqual(environment["ORBE_JOB_WORKSPACE"], .string(wc.current.id.uuidString))
    XCTAssertNil(environment["ORBE_JOB_ARTIFACTS"], "前提: 実行の後につないだ CLI")
  }

  func testARerunTakesTheConversationFromAnIdleTabOnly() throws {
    let id = try start(steps: [
      JobRunnerTests.agent("a", "!say 1"),
      JobRunnerTests.agent("b", "!permission deploy", ["continueFrom": "a", "dependsOn": ["a"]]),
    ])
    wc.openConversation(of: try XCTUnwrap(awaitJobPill().jobNotice))
    let body = try XCTUnwrap(wc.visibleTab?.harnessBody)
    try allow(in: body)
    try awaitRun(id)
    _ = try tabHub(of: body)

    _ = try runner.rerun(id, from: ["b"])
    pumpMain(until: { body.isHeldByJob }, timeout: 20, "ジョブが会話を引き取らない")
    try allow(in: body)
    try awaitRun(id)
    XCTAssertEqual(try runner.store.run(id)?.run.get().status, .succeeded)

    let hub = try tabHub(of: body)
    hub.submitHuman("!permission mine")
    pumpMain(until: { hub.currentInquiry != nil }, timeout: 20, "タブの会話が動かない")
    wc.session.select(0)
    _ = try runner.rerun(id, from: ["b"])
    try awaitRun(id)

    let run = try XCTUnwrap(runner.store.run(id)).run.get()
    XCTAssertEqual(
      run.steps["b"]?.reason, "continueFrom: the conversation is in use in a tab")
    XCTAssertTrue(try tabHub(of: body) === hub)
    XCTAssertNotNil(hub.currentInquiry, "タブの作業は続く")
  }

  func testATabWaitsAfterTheAgentCrashesWhileTheRunGoesOn() throws {
    let gate = try CommandGate()
    let id = try start(steps: [
      JobRunnerTests.agent("a", "!permission first\n!crash 3 broken", ["allowFailure": true]),
      JobRunnerTests.shell("wait", gate.wait, ["dependsOn": ["a"], "on": "failed"]),
      JobRunnerTests.agent("b", "!say 2", ["continueFrom": "a", "dependsOn": ["wait"]]),
    ])
    wc.openConversation(of: try XCTUnwrap(awaitJobPill().jobNotice))
    let body = try XCTUnwrap(wc.visibleTab?.harnessBody)
    try allow(in: body)

    pumpMain(
      until: { runner.runs[id]?.steps["wait"]?.status == .running }, timeout: 20, "前のステップが終わらない")

    XCTAssertTrue(body.isAwaitingJob, "\(body.binding)")
    XCTAssertEqual(wc.harnessHost(of: body)?.streamModel?.canCompose, false)

    try gate.open()
    try awaitRun(id)
    XCTAssertEqual(try runner.store.run(id)?.run.get().status, .succeeded)
    XCTAssertEqual(try tabHub(of: body).owner, .tab)
  }

  func testATabWaitsEvenIfTheJobDatabaseCannotBeRead() throws {
    let gate = try CommandGate()
    let id = try start(steps: [
      JobRunnerTests.agent("a", "!say 1"),
      JobRunnerTests.shell("wait", gate.wait, ["dependsOn": ["a"]]),
      JobRunnerTests.agent("b", "!say 2", ["continueFrom": "a", "dependsOn": ["wait"]]),
    ])
    pumpMain(
      until: { runner.runs[id]?.steps["wait"]?.status == .running }, timeout: 20, "前のステップが終わらない")
    let conversations = try runner.conversationsToOpen(of: id)

    try execute("ALTER TABLE step_attempts RENAME TO unreadable")
    let body = try XCTUnwrap(wc.session.openFirst(of: conversations)?.tab.harnessBody)
    XCTAssertTrue(body.isAwaitingJob, "\(body.binding)")
    try execute("ALTER TABLE unreadable RENAME TO step_attempts")

    try gate.open()
    try awaitRun(id)
    XCTAssertEqual(try runner.store.run(id)?.run.get().status, .succeeded)
    XCTAssertEqual(try tabHub(of: body).owner, .tab)
  }

  func testATabKeepsAConversationThatEndedBeforeItsPromptWasSent() throws {
    try wc.harnessRuntime.configStore.setGlobalFallbackPriority([Support.fake(.claude)])
    let usage = wc.harnessRuntime.usageStore
    usage.store(
      usage.quota(for: .claude), state: .loaded,
      pools: [HarnessFallbackFixtures.pool("plan", fiveHour: 100)], updatedAt: Date(),
      overage: nil)
    let id = try start("!say 1")
    pumpMain(
      until: {
        wc.harnessHubRegistry.activeHubs.contains { $0.rootSession.recoveryWait != nil }
      }, timeout: 20, "枠の回復を待たない")
    let body = try XCTUnwrap(
      wc.session.openFirst(of: runner.conversationsToOpen(of: id))?.tab.harnessBody)
    XCTAssertTrue(body.isHeldByJob, "\(body.binding)")

    let cli = try XCTUnwrap(runner.store.openAttempts().first?.processGroups.first)
    XCTAssertEqual(kill(cli, SIGKILL), 0)
    try awaitRun(id)

    XCTAssertEqual(try runner.store.run(id)?.run.get().status, .failed)
    XCTAssertNil(body.draftConfig, "空の下書きになった")
    let hub = try tabHub(of: body)
    XCTAssertEqual(hub.owner, .tab)
    let connections = hub.entries(forSession: "s1").compactMap { entry in
      if case .connected(let info) = entry { info } else { nil }
    }
    XCTAssertEqual(connections.map(\.resumed), [false, false], "CLI に記録の無いセッションは再開できない")
    XCTAssertEqual(connections.map(\.model), ["fake-small", "fake-small"])
  }

  func testARerunReleasesThePreviousConversationWhileTheRunGoesOn() throws {
    let gate = try CommandGate()
    let id = try start(steps: [
      JobRunnerTests.agent("a", "!say 1"), JobRunnerTests.shell("wait", gate.wait),
    ])
    pumpMain(
      until: { runner.runs[id]?.steps["a"]?.status == .succeeded }, timeout: 20, "前のステップが終わらない")
    let body = try XCTUnwrap(
      wc.session.openFirst(of: runner.conversationsToOpen(of: id))?.tab.harnessBody)
    XCTAssertTrue(body.isAwaitingJob, "\(body.binding)")

    _ = try runner.rerun(id, from: ["a"])

    XCTAssertEqual(try tabHub(of: body).owner, .tab)
    XCTAssertNotNil(runner.runs[id], "前提: 実行は続いている")
    try gate.open()
    try awaitRun(id)
  }

  func testATabConnectsOnceTheLeftoverRunsAreKnown() throws {
    for (job, prompt, status) in [
      ("leftover", "!permission deploy", JobRunStatus.cancelled), ("ended", "!say 1", .succeeded),
    ] {
      let id = try start(prompt, job: job)
      if status == .succeeded {
        try awaitRun(id)
      } else {
        try closeTab(of: XCTUnwrap(awaitJobPill().jobNotice))
      }
      let conversation = try XCTUnwrap(runner.conversationsToOpen(of: id).first)
      runner.closeAndStop()
      pumpMain(until: { runner.isIdle }, timeout: 20, "前提: 会話が止まる")
      runner = makeRunner()
      wc.session.connectJobs(runner)
      wc.session.attention.connect(runner)
      XCTAssertEqual(runner.phase, .preparing, "前提")

      let tab = try XCTUnwrap(wc.session.openFirst(of: [conversation])?.tab)

      let body = try XCTUnwrap(tab.harnessBody)
      XCTAssertTrue(body.isAwaitingJob, "\(job): \(body.binding)")
      XCTAssertEqual(wc.harnessHost(of: body)?.streamModel?.canCompose, false, job)
      wc.session.select(0)
      pumpMain(until: { !body.isAwaitingJob }, timeout: 20, "\(job): ジョブを待ち続ける")
      XCTAssertEqual(try tabHub(of: body).owner, .tab)
      XCTAssertEqual(try runner.store.run(id)?.status, status, job)
      XCTAssertEqual(wc.harnessHost(of: body)?.streamModel?.canCompose, true, job)
    }
  }

  func testAKeptDormantTabIsCountedOnceTheRunIsOver() throws {
    let id = try start(steps: [
      JobRunnerTests.agent("a", "!say 1"),
      JobRunnerTests.agent("b", "!say 2", ["continueFrom": "a", "dependsOn": ["a"]]),
      JobRunnerTests.agent("c", "!say 3"),
    ])
    let last = StepAddress(run: id, step: "b")
    try runner.hold(last)
    pumpMain(
      until: { runner.runs[id]?.steps["a"]?.status == .succeeded && runner.isIdle }, timeout: 20,
      "前のステップが終わらない")
    let conversation = try XCTUnwrap(runner.conversationsToOpen(of: id, step: "a").first).id
    let undrafted = try XCTUnwrap(runner.conversationsToOpen(of: id, step: "c").first).id
    wc.harnessConversationStore.scheduleComposerDraftSave(
      "書きかけ", scope: .conversation(conversation))
    runner.close()
    runner = makeRunner()
    wc.session.connectJobs(runner)
    wc.session.attention.connect(runner)
    _ = wc.session.openTab(workspaceIndex: wc.activeWorkspace, cwd: TestScratch.caseDir.path)
    for conversation in [UUID(), conversation, undrafted] {
      XCTAssertNotNil(
        wc.session.restoreDormantHarnessTab(
          cwd: TestScratch.caseDir.path, conversationId: conversation,
          intoWorkspaceAt: wc.activeWorkspace))
    }
    XCTAssertEqual(runner.phase, .preparing, "前提")
    XCTAssertEqual(wc.current.dormantAgentCount(), 1, "ジョブと関係のない会話だけを数える")

    pumpMain(until: { runner.phase == .ready }, "ジョブを操作できるようにならない")
    XCTAssertNotNil(runner.runs[id], "前提: 実行が残っている")
    wc.showWorkspacePalette()
    let palette = try XCTUnwrap(wc.model.workspacePalette)
    let counts = { palette.items.first(where: \.isActive)?.live.rollup.map(\.count) }
    XCTAssertEqual(counts(), [1])

    try runner.release(last)
    try awaitRun(id)
    pumpMain(until: { counts() == [2] }, "終わった実行の会話を数えない")
    XCTAssertFalse(wc.store.containsHarnessConversation(undrafted), "書きかけの無いタブが残る")
  }
}

extension JobConversationTabTests {
  private func makeRunner() -> JobRunner {
    JobRunner(
      extensionCatalog: { _ in nil }, workspaceFolder: { [unowned self] _ in folder },
      windowUsage: { [unowned self] in wc.windowUsage() },
      harness: JobConversations(wc.harnessRuntime)
    )
  }

  private func execute(_ sql: String) throws { try runner.store.perform { try $0.db.exec(sql) } }

  func start(_ prompt: String, job: String = "job") throws -> UUID {
    try start(steps: [JobRunnerTests.agent("a", prompt)], job: job)
  }

  func start(
    _ fields: JobFields = [:], steps: [JobFields], job: String = "job"
  ) throws -> UUID {
    let workspace = wc.current.id
    let definition = try JobStoreTests.define(job, fields, steps: steps)
    _ = try runner.setJob(definition, in: workspace, basedOn: nil)
    return try runner.start(JobKey(workspace: workspace, id: job), params: [:])
  }

  func awaitRun(_ id: UUID) throws {
    pumpMain(until: { runner.runs[id] == nil }, timeout: 20, "実行が終わらない")
  }

  func tabHub(of body: HarnessTabBody) throws -> HarnessHub {
    pumpMain(until: { Self.hub(of: body)?.owner == .tab }, timeout: 20, "タブがつながらない")
    return try XCTUnwrap(Self.hub(of: body))
  }

  private static func hub(of body: HarnessTabBody) -> HarnessHub? {
    if case .live(let hub) = body.binding { hub } else { nil }
  }

  func allow(in body: HarnessTabBody) throws {
    pumpMain(until: { Self.hub(of: body)?.currentInquiry != nil }, timeout: 20, "確認待ちにならない")
    let hub = try XCTUnwrap(Self.hub(of: body))
    try hub.answer(
      inquiryId: XCTUnwrap(hub.currentInquiry).id, with: .permission(optionId: "allow"))
  }

  private func inquiryDock(
    of tab: WorkspaceTab
  ) throws -> (dock: HarnessInquiryDockModel, inquiry: String) {
    let dock = try XCTUnwrap(wc.harnessHost(of: tab)?.streamModel?.inquiryDock)
    pumpMain(until: { dock.activeInquiryId != nil }, "確認カードが出ない")
    return (dock, try XCTUnwrap(dock.activeInquiryId))
  }

  func closeTab(of notice: JobNotice) throws {
    let conversation = try XCTUnwrap(notice.wait?.conversation)
    wc.closeTab(try XCTUnwrap(wc.store.tab(forHarnessConversationId: conversation)))
  }

  func awaitJobPill() throws -> AttentionStore.Transient {
    pumpMain(
      until: { wc.attentionStore.transient?.jobNotice != nil }, timeout: 20, "確認待ちを知らせない")
    return try XCTUnwrap(wc.attentionStore.transient)
  }
}
