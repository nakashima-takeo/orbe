import OrbeJobCore
import OrbeSound
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobConversationTabTests {
  func testMissedWaitsAreShownAgainWithoutReplacingAPill() throws {
    _ = try start("!permission deploy", job: "first")
    let first = try XCTUnwrap(awaitJobPill().jobNotice)
    _ = try start("!permission deploy", job: "second")
    pumpMain(until: { shown != first }, timeout: 20, "次の確認待ちを知らせない")
    let second = try XCTUnwrap(shown)

    wc.remindOfJobs(isFrontmost: true)
    XCTAssertEqual(shown, second, "出ている間は替えない")

    wc.attentionStore.transientClicked()
    wc.remindOfJobs(isFrontmost: true)
    XCTAssertEqual(shown, first, "クリックしたピルは、もう出ていない")

    wc.openConversation(of: first)
    expirePill()
    wc.remindOfJobs(isFrontmost: false)
    XCTAssertEqual(shown, second, "会話のタブを見ている")
    XCTAssertEqual(try playedSounds(), [.waiting, .waiting])

    let failed = try fail("failing")
    wc.remindOfJobs(isFrontmost: true)
    XCTAssertEqual(shown?.event, .failed(run: failed), "確認待ちが、失敗の知らせを消した")
  }

  func testMissedFailuresAreShownOnceWhenOrbeReturnsToTheFront() throws {
    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    window.isKey = false
    _ = try fail("older")
    let latest = try fail("latest")
    operate()
    _ = try fail("clicked")
    wc.openConversation(of: try XCTUnwrap(shown))
    _ = try start("!permission deploy", job: "asking")
    pumpMain(until: { shown?.wait != nil }, timeout: 20, "確認待ちを知らせない")
    let sounds = try playedSounds()

    expirePill()
    wc.remindOfJobs(isFrontmost: false)
    XCTAssertNotNil(shown?.wait, "スリープから戻っただけでは、失敗を出さない")

    window.isKey = true
    expirePill()
    wc.remindOfJobs(isFrontmost: true)
    XCTAssertEqual(shown?.event, .failed(run: latest))
    XCTAssertEqual(others, "ほか 1 件")

    expirePill()
    wc.remindOfJobs(isFrontmost: true)
    XCTAssertNotNil(shown?.wait, "失敗を 2 回出し直した")
    XCTAssertEqual(try playedSounds(), sounds)
  }

  func testAFailureMissedAtTheFrontIsShownAtTheNextOperation() throws {
    let id = try fail("job")
    wc.attentionStore.transient = nil

    NSApp.sendEvent(.key("a", []))
    XCTAssertNil(shown, "ウィンドウの外の操作で知らせた")
    operate()

    XCTAssertEqual(shown?.event, .failed(run: id))
    XCTAssertNil(others)
    XCTAssertEqual(try playedSounds(), [.done])
    wc.attentionStore.transient = nil
    operate()
    XCTAssertNil(shown, "2 回出し直した")
  }

  func testAFailureShownWhileOperatingIsNotShownAgain() throws {
    let replaced = try fail("replaced")
    _ = try fail("seen")
    operate()
    wc.attentionStore.transient = nil

    operate()

    XCTAssertEqual(shown?.event, .failed(run: replaced))
    XCTAssertNil(others)
    wc.attentionStore.transient = nil
    wc.remindOfJobs(isFrontmost: true)
    XCTAssertNil(shown)
  }

  func testAFailureInFullScreenIsShownAfterLeavingIt() throws {
    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    window.isFullScreen = true
    let id = try fail("job")

    operate()
    wc.attentionStore.transient = nil
    operate()
    wc.remindOfJobs(isFrontmost: true)
    XCTAssertNil(shown, "メニューバーが隠れている間に出し直した")

    window.isFullScreen = false
    operate()
    XCTAssertEqual(shown?.event, .failed(run: id))
  }

  func testAFailureIsNotShownWhileSwitchingToFullScreen() throws {
    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    let id = try fail("job")

    window.isSwitchingToFullScreen = true
    operate()
    wc.attentionStore.transient = nil
    operate()
    XCTAssertNil(shown, "全画面へ切り替えている間に出し直した")

    window.isSwitchingToFullScreen = false
    operate()
    XCTAssertEqual(shown?.event, .failed(run: id))
  }

  func testFullScreenIsReportedWhenASwitchEndsOrFails() throws {
    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    let attention = wc.session.attention
    window.isFullScreen = true
    XCTAssertTrue(attention.visibility.isFullScreen, "全画面に入った")
    window.isFullScreen = false
    XCTAssertFalse(attention.visibility.isFullScreen, "全画面を抜けた")

    window.isSwitchingToFullScreen = true
    wc.windowDidFailToExitFullScreen(window)
    XCTAssertTrue(attention.visibility.isFullScreen, "全画面を抜けられなかった")
    window.isSwitchingToFullScreen = false
    wc.windowDidFailToEnterFullScreen(window)
    XCTAssertFalse(attention.visibility.isFullScreen, "全画面に入れなかった")
  }

  func testTheAppConnectsTheJobsAndRemindsWhenItBecomesActive() throws {
    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    runner.close()
    let delegate = AppDelegate(launchMode: .interactive)
    delegate.isGlobalMonitoringPermitted = { false }
    delegate.windowController = wc
    delegate.startJobRunner()
    defer { ControlServer.shared.jobs = nil }
    runner = try XCTUnwrap(ControlServer.shared.jobs)
    runner.isAwaitingTabs = false
    pumpMain(until: { runner.phase == .ready }, "ジョブを操作できるようにならない")
    try misfire("job")
    XCTAssertEqual(wc.session.jobsToConfirm?(wc.current.id).registered, 1)
    let becomeActive = {
      delegate.applicationDidBecomeActive(
        Notification(name: NSApplication.didBecomeActiveNotification))
      nextTurn()
    }

    wc.attentionStore.transient = nil
    window.isSwitchingToFullScreen = true
    becomeActive()
    XCTAssertNil(shown, "全画面へ切り替えている間に出し直した")

    window.isSwitchingToFullScreen = false
    becomeActive()
    XCTAssertEqual(shown?.name, "job")
  }

  func testARerunFailureIsNotShownAgain() throws {
    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    window.isKey = false
    let fixed = TestScratch.caseDir.appendingPathComponent("fixed")
    let id = try start(steps: [JobRunnerTests.shell("a", "test -e '\(fixed.path)'")])
    try awaitRun(id)
    XCTAssertEqual(shown?.event, .failed(run: id), "前提")
    try Data().write(to: fixed)
    _ = try runner.rerun(id)
    try awaitRun(id)
    XCTAssertEqual(try runner.store.run(id)?.status, .succeeded, "前提")

    wc.attentionStore.transient = nil
    window.isKey = true
    wc.remindOfJobs(isFrontmost: true)

    XCTAssertNil(shown)
  }

  func testARunThatFailsAgainAtOnceIsShownAgain() throws {
    let id = try start(
      ["params": ["blank": ["type": "string", "default": " "]]],
      steps: [JobRunnerTests.agent("a", "{{params.blank}}")])
    XCTAssertEqual(shown?.event, .failed(run: id), "前提")
    _ = try runner.rerun(id)
    XCTAssertNil(runner.runs[id], "前提: その場で失敗している")

    wc.attentionStore.transient = nil
    operate()

    XCTAssertEqual(shown?.event, .failed(run: id))
  }

  func testMissedTriggerProblemsComeBeforeFailures() throws {
    try misfire("fixed")
    try misfire("older")
    try misfire("latest")
    let failed = try fail("failing")
    _ = try runner.emit("fixed", payload: .number(1), in: wc.current.id)

    wc.attentionStore.transient = nil
    operate()
    XCTAssertEqual(shown?.name, "latest")
    XCTAssertEqual(shown?.isTriggerProblem, true)
    XCTAssertEqual(others, "ほか 1 件")

    wc.attentionStore.transient = nil
    operate()
    XCTAssertEqual(shown?.event, .failed(run: failed))
    XCTAssertNil(others)

    wc.attentionStore.transient = nil
    operate()
    XCTAssertNil(shown)
  }

  func testClickingATriggerProblemGoesToTheWorkspaceOfTheJob() throws {
    try misfire("job")
    let notice = try XCTUnwrap(shown)
    let workspace = wc.current.id
    wc.session.createWorkspace(name: "other", rootPath: TestScratch.caseDir.path)
    XCTAssertNotEqual(wc.current.id, workspace, "前提: 別の workspace にいる")

    wc.openConversation(of: notice)

    XCTAssertEqual(wc.current.id, workspace)
  }

  func testEveryWaitIsListedAndCountedUntilAnsweredAndOpensItsOwnConversation() throws {
    let (working, responder) = (try XCTUnwrap(wc.activeTab), wc.window.firstResponder)
    let id = try start(
      ["notify": "none"], steps: ["a", "b"].map { JobRunnerTests.agent($0, "!permission \($0)") })
    pumpMain(until: { runner.conversationWaits.count == 2 }, timeout: 20, "確認待ちが 2 つにならない")
    let waits = runner.conversationWaits
    XCTAssertEqual(
      try runner.conversationsToOpen(of: id).map(\.id), waits.map(\.conversation), "前提")
    pumpMain(until: { wc.attentionStore.count == 2 }, "確認待ちを件数に加えない")
    let rows = wc.attentionStore.rows
    XCTAssertEqual(
      rows.map(\.source), waits.reversed().map(AttentionRow.Source.job), "新しい順に並ばない")
    XCTAssertEqual(Set(rows.map(\.message)), ["a", "b"], "確認の内容を出さない")
    XCTAssertNil(shown)
    XCTAssertEqual(try playedSounds(), [])
    XCTAssertEqual(
      Set(wc.current.tabs.compactMap { $0.harnessBody?.conversationId }),
      Set(waits.map(\.conversation)), "会話のタブを開かない")
    XCTAssertTrue(wc.activeTab === working, "裏で開いたタブへ移った")
    XCTAssertTrue(wc.window.firstResponder === responder, "裏で開いたタブがフォーカスを取った")

    wc.closeTab(try XCTUnwrap(wc.store.tab(forHarnessConversationId: waits[0].conversation)))
    wc.session.createWorkspace(name: "other", rootPath: TestScratch.caseDir.path)
    XCTAssertEqual(waitingCount, 2)
    wc.session.attention.refresh()
    XCTAssertEqual(wc.attentionStore.rows, rows, "会話のタブを閉じると、行が変わる")
    wc.showWorkspacePalette()
    let palette = try XCTUnwrap(wc.model.workspacePalette)
    XCTAssertEqual(
      palette.items.flatMap(\.live.rollup).map(\.count), [2], "ジョブの無い workspace にも数えた")
    wc.dismissPalette()

    for (row, wait) in zip(rows, waits.reversed()) {
      wc.focusAttentionRow(row)
      XCTAssertEqual(wc.visibleTab?.harnessBody?.conversationId, wait.conversation)
    }
    wc.session.attention.refresh()
    XCTAssertEqual(wc.attentionStore.count, 2, "会話をタブで開くと、件数が変わる")

    try allow(in: XCTUnwrap(wc.visibleTab?.harnessBody))
    pumpMain(until: { wc.attentionStore.count == 1 }, timeout: 20, "答えた確認待ちが件数に残る")
    XCTAssertEqual(wc.attentionStore.rows.map(\.source), [.job(waits[1])])
    XCTAssertEqual(waitingCount, 1)
  }

  func testAnOpenTabDoesNotRepeatTheNotices() throws {
    let id = try start("!permission first\n!permission second\n!stop refusal")
    let first = try XCTUnwrap(awaitJobPill().jobNotice)
    wc.openConversation(of: first)
    let body = try XCTUnwrap(wc.visibleTab?.harnessBody)
    _ = wc.session.openTab(workspaceIndex: wc.activeWorkspace, cwd: TestScratch.caseDir.path)
    wc.harnessHost(of: body)?.streamModel?.composer.updateDraftFromUser("書きかけ")
    wc.attentionStore.transient = nil

    try allow(in: body)
    let second = try XCTUnwrap(awaitJobPill().jobNotice)
    XCTAssertNotEqual(second, first)
    wc.flushChrome()
    XCTAssertEqual(
      wc.attentionStore.rows.map(\.source), second.wait.map { [.job($0)] }, "タブの状態は載せない")
    try allow(in: body)
    _ = try tabHub(of: body)

    XCTAssertEqual(shown?.event, .failed(run: id))
    XCTAssertEqual(try playedSounds(), [.waiting, .waiting, .done])
  }

  private var shown: JobNotice? { wc.attentionStore.transient?.jobNotice }

  private var waitingCount: Int? {
    wc.flushChrome()
    return wc.statusModel.rollup.first { $0.state == "waiting" }?.count
  }

  private var others: String? {
    guard case .job(_, _, let others) = wc.attentionStore.transient?.content else { return nil }
    return others
  }

  private func operate() { NSApp.sendEvent(.mouse(.otherMouseDown, at: .zero, in: wc.window)) }

  private func expirePill() { wc.attentionStore.transient?.expiresAt = Date() }

  private func fail(_ job: String) throws -> UUID {
    let id = try start(steps: [JobRunnerTests.shell("a", "false")], job: job)
    try awaitRun(id)
    XCTAssertEqual(shown?.event, .failed(run: id), "前提: 失敗を知らせる")
    return id
  }

  private func misfire(_ job: String) throws {
    let trigger = JobRunnerTests.event(["event": job, "when": "trigger.payload > 0"])
    _ = try runner.setJob(
      JobStoreTests.define(
        job, ["triggers": [trigger]], steps: [JobRunnerTests.shell("a", "true")]),
      in: wc.current.id, basedOn: nil)
    _ = try runner.emit(job, payload: .string("x"), in: wc.current.id)
    XCTAssertEqual(shown?.name, job, "前提: 問題を知らせる")
  }

  private func playedSounds() throws -> [AgentSoundEvent] {
    try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake).played.map(\.event)
  }
}
