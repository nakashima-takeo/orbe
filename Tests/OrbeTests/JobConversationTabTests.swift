import OrbeJobCore
import OrbeSound
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ジョブの知らせから会話を開き、答え、閉じるまで。
/// 本物のジョブ・会話・ウィンドウの状態を、偽の CLI で動かす。
///
/// 壊れると何が起きるか: 確認待ちを知らせるピルから、答える場所へ行けない。同じ会話のタブが増える。
/// タブを閉じるとジョブが止まる。選びかけの答えが消える。ステップの間にタブが会話をつなぎ、次のステップが続けられない。
/// ジョブが終わった後、会話を続けられない。
/// ジョブの会話が、エージェントの一覧と件数に混ざる。実行が終わった会話が、件数から漏れる。
@MainActor
final class JobConversationTabTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  private var wc: WindowController!
  private var runner: JobRunner!

  override func setUpWithError() throws {
    try super.setUpWithError()
    try Support.stageBundledOrbeMcp()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    let window = OrbeWindowFake()
    window.isKey = true
    wc = WindowController(window: window)
    let settings = JobRunnerTests.fakeHarnessSettings()
    for key in HarnessAgentKind.allCases.map(SettingKeys.harnessAdapterCommand) {
      wc.settingsStore.applyGlobal(SettingChange(key, settings[key]))
    }
    runner = makeRunner()
    wc.connectJobs(runner)
    var isReady = false
    runner.whenReady { isReady = true }
    pumpMain(until: { isReady }, "ジョブを操作できるようにならない")
  }

  override func tearDown() {
    runner.close()
    pumpMain(until: { runner.isIdle }, timeout: 20, "会話が残っている")
    wc.finalizeHarnessForTermination()
    super.tearDown()
  }

  func testAWaitingConversationIsAnsweredInItsTab() throws {
    let question: [String: Any] = [
      "question": "どちらにしますか", "header": "選択", "multiSelect": false,
      "options": [["label": "A", "description": ""], ["label": "B", "description": ""]],
    ]
    let id = try start(
      Support.toolLine("AskUserQuestion", ["questions": [question, question]]))
    let transient = try awaitJobPill()
    let notice = try XCTUnwrap(transient.jobNotice)
    let conversation = try XCTUnwrap(notice.wait?.conversation)
    let others = wc.current.tabs
    XCTAssertEqual(wc.attentionStore.rows, [])

    wc.openConversation(of: notice)
    wc.openConversation(of: notice)

    let tab = try XCTUnwrap(wc.store.tab(forHarnessConversationId: conversation))
    XCTAssertEqual(wc.current.tabs.count, others.count + 1, "同じ会話のタブは 1 枚")
    XCTAssertTrue(wc.visibleTab === tab)
    XCTAssertEqual(tab.agentState, "waiting", "タブ自身の印は出す")
    XCTAssertEqual(wc.attentionStore.rows, [])
    XCTAssertEqual(AgentRollup.grandTotal(of: wc.workspaces), [:])
    let (dock, inquiry) = try inquiryDock(of: tab)
    dock.selectSingleOption(at: 1, focusOtherIfSelected: false)

    wc.closeTab(tab, origin: .gesture)

    XCTAssertNil(wc.window.attachedSheet, "ジョブは続くので、確認しない")
    XCTAssertFalse(wc.store.containsHarnessConversation(conversation))
    XCTAssertEqual(runner.runs[id]?.status, .waitingInput)
    let response = try wc.controlOpenConversation(runner.conversationsToOpen(of: id)).get()
    XCTAssertEqual(response["conversationId"] as? String, conversation.uuidString)
    let reopened = try XCTUnwrap(wc.visibleTab)
    XCTAssertEqual(reopened.id, response["tabId"] as? Int)
    let body = try XCTUnwrap(reopened.harnessBody)
    XCTAssertEqual(
      try inquiryDock(of: reopened).dock.questionDraft(for: inquiry, count: 2).items[0]
        .selectedOptionIndex, 1, "選びかけの答えが残る")

    guard case .live(let hub) = body.binding else { return XCTFail("つながっていない") }
    try hub.answer(inquiryId: inquiry, with: .question(answers: ["A", "B"]))

    try awaitRun(id)
    XCTAssertEqual(try runner.store.run(id)?.run.get().status, .succeeded)
    XCTAssertEqual(wc.attentionStore.transient?.retracted, true, "答えたら、知らせを取り下げる")
  }

  /// ステップの間は、理由を見せて入力を受け付けず、つなぎ直しもしない。次のステップが会話を続けるとつながり、実行が終わると、
  /// タブが会話の持ち主になる。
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
    let stream = try XCTUnwrap(body.hostView.streamModel)
    XCTAssertEqual(body.conversationTitle, "!permission first", "指示文が会話の名前になる")
    try allow(in: body)

    pumpMain(
      until: { runner.runs[id]?.steps["wait"]?.status == .running }, timeout: 20, "前のステップが終わらない")
    wc.retryHarnessConnect(for: tab)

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
  }

  /// やり直したステップが続ける会話を、タブがつないでいるとき。AI が休んでいれば、ジョブが引き取り、終わるとタブへ返す。AI が
  /// 動いていれば、タブの作業を止めずに、ステップを失敗にする。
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
    _ = try runner.rerun(id, from: ["b"])
    try awaitRun(id)

    let run = try XCTUnwrap(runner.store.run(id)).run.get()
    XCTAssertEqual(
      run.steps["b"]?.reason, "continueFrom: the conversation is in use in a tab")
    XCTAssertTrue(try tabHub(of: body) === hub)
    XCTAssertNotNil(hub.currentInquiry, "タブの作業は続く")
  }

  /// 前のステップの AI が異常終了した後も、実行が続いている間は、タブから会話をつながない。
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
    XCTAssertEqual(body.hostView.streamModel?.canCompose, false)

    try gate.open()
    try awaitRun(id)
    XCTAssertEqual(try runner.store.run(id)?.run.get().status, .succeeded)
    XCTAssertEqual(try tabHub(of: body).owner, .tab)
  }

  /// ジョブの DB を読めない間に開いたタブも、実行が続いている間は、会話をつながない。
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
    let body = try XCTUnwrap(wc.openFirst(of: conversations)?.tab.harnessBody)
    XCTAssertTrue(body.isAwaitingJob, "\(body.binding)")
    try execute("ALTER TABLE unreadable RENAME TO step_attempts")

    try gate.open()
    try awaitRun(id)
    XCTAssertEqual(try runner.store.run(id)?.run.get().status, .succeeded)
    XCTAssertEqual(try tabHub(of: body).owner, .tab)
  }

  /// 利用枠の回復を待ち、指示文をまだ送っていない間に CLI が異常終了しても、開いていたタブで会話を続けられる。
  func testATabKeepsAConversationThatEndedBeforeItsPromptWasSent() throws {
    try wc.harnessRuntime.configStore.setGlobalFallbackPriority(
      [Support.fake(.claude)], scope: .global)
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
      wc.openFirst(of: runner.conversationsToOpen(of: id))?.tab.harnessBody)
    XCTAssertTrue(body.isHeldByJob, "\(body.binding)")

    let cli = try XCTUnwrap(runner.store.openAttempts().first?.processGroups.first)
    XCTAssertEqual(kill(cli.number, SIGKILL), 0)
    try awaitRun(id)

    XCTAssertEqual(try runner.store.run(id)?.run.get().status, .failed)
    XCTAssertNil(body.draftConfig, "空の下書きになった")
    XCTAssertEqual(try tabHub(of: body).owner, .tab)
  }

  /// Orbe の起動の直後は、会話を使う実行が残っているかが分かるまで、タブからつながない。
  /// Orbe を閉じたときに答えを待っていた会話も、実行が中断になった後に、タブで続けられる。
  func testATabConnectsOnceTheLeftoverRunsAreKnown() throws {
    let id = try start("!permission deploy")
    _ = try awaitJobPill()
    let conversation = try XCTUnwrap(runner.conversationsToOpen(of: id).first)
    runner.close()
    pumpMain(until: { runner.isIdle }, timeout: 20, "前提: 会話が止まる")
    runner = makeRunner()
    wc.connectJobs(runner)
    XCTAssertEqual(runner.phase, .preparing, "前提")

    let tab = try XCTUnwrap(wc.openFirst(of: [conversation])?.tab)

    let body = try XCTUnwrap(tab.harnessBody)
    XCTAssertTrue(body.isAwaitingJob, "\(body.binding)")
    XCTAssertEqual(body.hostView.streamModel?.canCompose, false)
    XCTAssertEqual(try tabHub(of: body).owner, .tab)
    XCTAssertEqual(try runner.store.run(id)?.status, .cancelled)
    XCTAssertEqual(body.hostView.streamModel?.canCompose, true)
  }

  /// 再起動の後の休んでいるタブも、起きているタブと同じ基準で件数に入れる。会話を使う実行が残っているかが分かるまでと、残っている間は
  /// 数えない。実行が終わると、workspace パレットを開いたままでも、ほかの会話と同じように数える。
  func testADormantTabIsCountedOnceTheRunIsOver() throws {
    let id = try start(steps: [
      JobRunnerTests.agent("a", "!say 1"),
      JobRunnerTests.agent("b", "!say 2", ["continueFrom": "a", "dependsOn": ["a"]]),
    ])
    let last = StepAddress(run: id, step: "b")
    try runner.hold(last)
    pumpMain(
      until: { runner.runs[id]?.steps["a"]?.status == .succeeded && runner.isIdle }, timeout: 20,
      "前のステップが終わらない")
    let conversation = try XCTUnwrap(runner.conversationsToOpen(of: id).first).id
    runner.close()
    runner = makeRunner()
    wc.connectJobs(runner)
    _ = wc.openTab(workspaceIndex: wc.activeWorkspace, cwd: TestScratch.caseDir.path)
    for conversation in [UUID(), conversation] {
      XCTAssertNotNil(
        wc.restoreDormantHarnessTab(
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
  }

  /// 見落とした確認待ちは、その会話のタブを見ておらず、その知らせが出てもいないときだけ、音を鳴らさず再び知らせる。
  func testAMissedWaitIsShownAgain() throws {
    _ = try start("!permission deploy")
    let transient = try awaitJobPill()
    let notice = try XCTUnwrap(transient.jobNotice)

    wc.remindOfJobWait()
    XCTAssertEqual(wc.attentionStore.transient?.arrivedAt, transient.arrivedAt, "出ている間は替えない")

    wc.attentionStore.transient = nil
    wc.remindOfJobWait()
    XCTAssertEqual(wc.attentionStore.transient?.jobNotice, notice)
    XCTAssertEqual(try playedSounds(), [.waiting])

    wc.openConversation(of: notice)
    wc.attentionStore.transient = nil
    wc.remindOfJobWait()
    XCTAssertNil(wc.attentionStore.transient, "会話のタブを見ている")
  }

  /// 会話のタブを開いていても、知らせるのはジョブだけ。タブの状態の変化としては知らせず、確認待ちも結果も 1 回ずつになる。
  func testAnOpenTabDoesNotRepeatTheNotices() throws {
    let id = try start("!permission first\n!permission second\n!stop refusal")
    let first = try XCTUnwrap(awaitJobPill().jobNotice)
    wc.openConversation(of: first)
    let body = try XCTUnwrap(wc.visibleTab?.harnessBody)
    _ = wc.openTab(workspaceIndex: wc.activeWorkspace, cwd: TestScratch.caseDir.path)
    wc.attentionStore.transient = nil

    try allow(in: body)
    XCTAssertNotEqual(try awaitJobPill().jobNotice, first)
    XCTAssertEqual(wc.attentionStore.rows, [])
    try allow(in: body)
    _ = try tabHub(of: body)

    XCTAssertEqual(wc.attentionStore.transient?.jobNotice?.event, .failed(run: id))
    XCTAssertEqual(try playedSounds(), [.waiting, .waiting, .done])
  }
}

extension JobConversationTabTests {
  private func makeRunner() -> JobRunner {
    JobRunner(
      extensionCatalog: { _ in nil }, workspaceFolder: { _ in TestScratch.caseDir.path },
      harness: JobConversations(wc.harnessRuntime))
  }

  /// 運転中のジョブ DB を直に書き換える。
  private func execute(_ sql: String) throws { try runner.store.perform { try $0.db.exec(sql) } }

  private func start(_ prompt: String) throws -> UUID {
    try start(steps: [JobRunnerTests.agent("a", prompt)])
  }

  private func start(steps: [JobFields]) throws -> UUID {
    let workspace = wc.current.id
    let definition = try JobStoreTests.define("job", steps: steps)
    _ = try runner.setJob(definition, in: workspace, basedOn: nil)
    return try runner.start(JobKey(workspace: workspace, id: "job"), params: [:])
  }

  private func awaitRun(_ id: UUID) throws {
    pumpMain(until: { runner.runs[id] == nil }, timeout: 20, "実行が終わらない")
  }

  /// ジョブの手を離れ、タブがつないだ会話。
  private func tabHub(of body: HarnessTabBody) throws -> HarnessHub {
    pumpMain(until: { Self.hub(of: body)?.owner == .tab }, timeout: 20, "タブがつながらない")
    return try XCTUnwrap(Self.hub(of: body))
  }

  private static func hub(of body: HarnessTabBody) -> HarnessHub? {
    if case .live(let hub) = body.binding { hub } else { nil }
  }

  private func allow(in body: HarnessTabBody) throws {
    pumpMain(until: { Self.hub(of: body)?.currentInquiry != nil }, timeout: 20, "確認待ちにならない")
    let hub = try XCTUnwrap(Self.hub(of: body))
    try hub.answer(
      inquiryId: XCTUnwrap(hub.currentInquiry).id, with: .permission(optionId: "allow"))
  }

  private func inquiryDock(
    of tab: WorkspaceTab
  ) throws -> (dock: HarnessInquiryDockModel, inquiry: String) {
    let dock = try XCTUnwrap(tab.harnessBody?.hostView.streamModel?.inquiryDock)
    pumpMain(until: { dock.activeInquiryId != nil }, "確認カードが出ない")
    return (dock, try XCTUnwrap(dock.activeInquiryId))
  }

  private func playedSounds() throws -> [AgentSoundEvent] {
    try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake).played.map(\.event)
  }

  private func awaitJobPill() throws -> AttentionStore.Transient {
    pumpMain(
      until: { wc.attentionStore.transient?.jobNotice != nil }, timeout: 20, "確認待ちを知らせない")
    return try XCTUnwrap(wc.attentionStore.transient)
  }
}
