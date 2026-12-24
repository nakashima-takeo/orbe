import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ジョブの知らせから会話を開き、答え、閉じるまで。
/// 本物のジョブ・会話・ウィンドウの状態を、偽の CLI で動かす。
///
/// 壊れると何が起きるか: 確認待ちを知らせるピルから、答える場所へ行けない。同じ会話のタブが増える。
/// タブを閉じるとジョブが止まる。選びかけの答えが消える。ジョブが終わった会話のタブがエラーになる。
/// ジョブの会話が、エージェントの一覧と件数に混ざる。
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
    wc.harnessRuntime.effectiveSettingsForWorkspace = { _ in settings }
    runner = JobRunner(
      extensionCatalog: { _ in nil }, workspaceFolder: { _ in TestScratch.caseDir.path },
      harness: JobConversations(wc.harnessRuntime))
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

    pumpMain(until: { runner.runs[id] == nil }, timeout: 20, "ジョブが続かない")
    XCTAssertEqual(try runner.store.run(id)?.run.get().status, .succeeded)
    guard case .saved(_, failure: nil) = body.binding else {
      return XCTFail("保存した会話の表示へ戻らない: \(body.binding)")
    }
    XCTAssertEqual(wc.attentionStore.transient?.retracted, true, "答えたら、知らせを取り下げる")
  }

  /// 見落とした確認待ちは、見ているタブの会話でも、出ている知らせでもないときにだけ、もう一度知らせる。
  /// タブを開いた会話も、知らせるのはジョブだけで、タブの状態の変化としては知らせない。
  func testAMissedWaitIsShownAgain() throws {
    _ = try start("!permission first\n!permission second")
    let transient = try awaitJobPill()
    let notice = try XCTUnwrap(transient.jobNotice)

    wc.remindOfJobWait()
    XCTAssertEqual(wc.attentionStore.transient?.arrivedAt, transient.arrivedAt, "出ている間は替えない")

    wc.attentionStore.transient = nil
    wc.remindOfJobWait()
    XCTAssertEqual(wc.attentionStore.transient?.jobNotice, notice)

    wc.openConversation(of: notice)
    wc.attentionStore.transient = nil
    wc.remindOfJobWait()
    XCTAssertNil(wc.attentionStore.transient, "会話のタブを見ている")

    let body = try XCTUnwrap(wc.visibleTab?.harnessBody)
    guard case .live(let hub) = body.binding else { return XCTFail("つながっていない") }
    _ = wc.openTab(workspaceIndex: wc.activeWorkspace, cwd: TestScratch.caseDir.path)
    try hub.answer(
      inquiryId: XCTUnwrap(hub.currentInquiry).id, with: .permission(optionId: "allow"))
    XCTAssertNotEqual(try awaitJobPill().jobNotice, notice)
    XCTAssertEqual(wc.attentionStore.rows, [])
  }

  private func start(_ prompt: String) throws -> UUID {
    let workspace = wc.current.id
    let definition = try JobStoreTests.define("job", steps: [JobRunnerTests.agent("a", prompt)])
    _ = try runner.setJob(definition, in: workspace, basedOn: nil)
    return try runner.start(JobKey(workspace: workspace, id: "job"), params: [:])
  }

  private func inquiryDock(
    of tab: WorkspaceTab
  ) throws -> (dock: HarnessInquiryDockModel, inquiry: String) {
    let dock = try XCTUnwrap(tab.harnessBody?.hostView.streamModel?.inquiryDock)
    pumpMain(until: { dock.activeInquiryId != nil }, "確認カードが出ない")
    return (dock, try XCTUnwrap(dock.activeInquiryId))
  }

  private func awaitJobPill() throws -> AttentionStore.Transient {
    pumpMain(
      until: { wc.attentionStore.transient?.jobNotice != nil }, timeout: 20, "確認待ちを知らせない")
    return try XCTUnwrap(wc.attentionStore.transient)
  }
}
