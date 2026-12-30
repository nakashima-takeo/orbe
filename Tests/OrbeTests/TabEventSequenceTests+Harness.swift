import OrbeTestSupport
import XCTest

@testable import Orbe

extension TabEventSequenceTests {
  func testAConversationReportsItsProgressInTheDisplayLanguage() throws {
    let dir = TestScratch.caseDir.path
    let wc = try open([
      WorkspaceState(name: "main", rootPath: dir, activeTab: 0, tabs: [.terminal(cwd: dir)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let terminalId = wc.current.tabs[0].id
    let id = try XCTUnwrap(wc.session.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
      .tabId
    let recorder = TabEventRecorder(wc)
    defer { recorder.teardown() }

    let hub = try connect(id, in: wc, firstInput: .composer("!say はじめに"))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    waitForState("idle", of: id, in: wc)
    hub.updateTitle("設計会議")
    XCTAssertEqual(
      recorder.take(),
      [
        .state("working", id), .title("!say はじめに", id),
        .state("done", id, message: "はじめに"), .state("idle", id), .title("設計会議", id),
      ], "前面での接続と応答")

    _ = try wc.session.controlFocusTab(tabId: terminalId).get()
    let answered = Support.outcomeCount(in: hub)
    hub.submitHuman("!permission 書き込み\n!say できました")
    let inquiry = try Support.waitForPermission(in: hub, title: "書き込み", sessionId: "s1")
    waitForState("waiting", of: id, in: wc)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: answered + 1)
    waitForState("done", of: id, in: wc)
    _ = try wc.session.controlFocusTab(tabId: id).get()
    _ = try wc.session.controlFocusTab(tabId: terminalId).get()
    XCTAssertEqual(
      recorder.take(),
      [
        .state("working", id), .state("waiting", id, message: "書き込み"),
        .state("working", id), .state("done", id, message: "permission: allowできました"),
        .state("idle", id),
      ], "背面での承認待ちと完了")

    for (language, message) in [(Language.ja, "ターンが失敗しました"), (.en, "Turn failed")] {
      wc.localization.language = language
      let ended = Support.outcomeCount(in: hub)
      hub.submitHuman("!stop max_tokens")
      Support.waitForOutcomes(in: hub, atLeast: ended + 1)
      waitForState("done", of: id, in: wc)
      XCTAssertEqual(
        recorder.take(), [.state("working", id), .state("done", id, message: message)])
    }

    hub.submitHuman("!crash 2")
    waitForState(nil, of: id, in: wc)
    try autoreleasepool {
      wc.session.closeTab(try XCTUnwrap(wc.session.controlResolveTab(id)), origin: .controlAPI)
    }
    nextTurn()
    XCTAssertEqual(
      recorder.take(), [.state("working", id), .state("clear", id), .closed(id)], "終了とタブを閉じる操作")
  }

  func testClosingAConversationWaitingForApprovalReportsOnlyThatItClosed() throws {
    let dir = TestScratch.caseDir.path
    let wc = try open([
      WorkspaceState(name: "main", rootPath: dir, activeTab: 0, tabs: [.terminal(cwd: dir)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let id = try XCTUnwrap(wc.session.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
      .tabId
    _ = try connect(id, in: wc, firstInput: .composer("!permission 閉じる"))
    waitForState("waiting", of: id, in: wc)
    let recorder = TabEventRecorder(wc)
    defer { recorder.teardown() }

    try autoreleasepool { _ = try wc.session.controlCloseTab(tabId: id).get() }
    nextTurn()

    XCTAssertEqual(recorder.take(), [.closed(id)])
  }

  private func connect(
    _ id: Int, in wc: WindowController, firstInput: HarnessHumanInput
  ) throws -> HarnessHub {
    let body = try XCTUnwrap(wc.session.controlResolveTab(id)?.harnessBody)
    body.cancelResumeTask()
    let gate = AsyncGate()
    defer { gate.release() }
    body.beginConnectTask(pendingFirstInput: firstInput) { _ in
      Task { _ = await gate.wait(resumeOnCancel: true) }
    }
    let hub = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: body.conversationId.uuidString, cwd: body.cwd,
          workspaceId: wc.current.id, workspaceRootPath: body.cwd,
          store: wc.harnessConversationStore))
    }
    body.attachHub(hub)
    return hub
  }

  private func waitForState(_ state: String?, of id: Int, in wc: WindowController) {
    pumpMain(
      until: { wc.session.controlResolveTab(id)?.agentState == state }, timeout: Support.timeout,
      "会話の状態が \(state ?? "無し") になる")
  }
}
