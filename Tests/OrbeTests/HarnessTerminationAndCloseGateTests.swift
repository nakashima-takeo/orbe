import AppKit
import Darwin
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessTerminationAndCloseGateTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  var repo: TempGitRepo!

  override func setUpWithError() throws {
    try super.setUpWithError()
    repo = try TempGitRepo()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  func edit(_ document: EditorDocument, _ text: String = "x") {
    document.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: text)
  }

  func restoreWorkspaces(
    _ workspaces: [WorkspaceState],
    active: Int = 0,
    harnessResumeConnector: WindowController.HarnessResumeConnector? = nil,
    terminals: any TabTerminals = TabTerminalsFake()
  ) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: active, workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController(
      window: OrbeWindowFake(), harnessResumeConnector: harnessResumeConnector,
      terminals: terminals)
  }

  func attachBusyHub(
    to tab: WorkspaceTab,
    in wc: WindowController,
    workspace: Workspace,
    permissionTitle: String = "gate"
  ) throws -> (hub: HarnessHub, inquiry: HarnessInquiry) {
    let body = try XCTUnwrap(tab.harnessBody)
    let root = workspace.rootPath.isEmpty ? nil : workspace.rootPath
    let hub = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: body.conversationId.uuidString, cwd: tab.cwd, workspaceId: workspace.id,
          workspaceRootPath: root, store: wc.harnessConversationStore))
    }
    body.attachHub(hub)
    hub.submitHuman("!permission \(permissionTitle)")
    let inquiry = try Support.waitForPermission(
      in: hub, title: permissionTitle, sessionId: "s1")
    return (hub, inquiry)
  }

  func testAppDelegateQuitConfirmsOnceAndWaitsForTheTerminalsAndHubsToEnd() throws {
    let convId = UUID()
    let terminals = TabTerminalsFake()
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0,
          tabs: [.harness(cwd: repo.root, conversationId: convId)])
      ], terminals: terminals)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let delegate = AppDelegate.failingOnConfirmation()
    var unsavedCalls = 0
    var busyKinds: [[HarnessCloseGate.BusyKind]] = []
    var replies: [Bool] = []
    delegate.replyToShouldTerminate = { replies.append($0) }
    ControlServer.shared.start(target: wc)
    ControlServer.shared.queue.sync {}
    defer { ControlServer.shared.stop() }
    assertControlServerAlive(for: wc)

    let doc = try wc.current.tabs[0].group.editor.open(repo.url("a.txt"), as: .pinned)
    edit(doc)
    delegate.confirmUnsaved = { _, _ in
      unsavedCalls += 1; return false
    }
    delegate.confirmBusy = { kind, _ in
      busyKinds.append(kind); return false
    }
    terminals.needsConfirmQuit = true
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateCancel)
    XCTAssertEqual(unsavedCalls, 1)
    XCTAssertTrue(busyKinds.isEmpty)
    XCTAssertEqual(delegate.terminationState, .idle)
    assertControlServerAlive(for: wc)

    delegate.confirmUnsaved = { _, _ in true }
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateCancel)
    let (hub, inquiry) = try attachBusyHub(
      to: wc.current.tabs[0], in: wc, workspace: wc.current, permissionTitle: "quit-gate")
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateCancel)
    terminals.needsConfirmQuit = false
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateCancel)
    XCTAssertEqual(busyKinds, [[.terminal], [.terminal, .harness], [.harness]])
    assertControlServerAlive(for: wc)

    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    busyKinds.removeAll()

    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateLater)
    XCTAssertTrue(busyKinds.isEmpty, ".idle 常駐親では確認を出さない")
    XCTAssertTrue(wc.isTerminatingHarness)
    assertControlServerStoppedSynchronously()
    XCTAssertEqual(delegate.terminationState, .shuttingDown)
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateLater)
    XCTAssertTrue(busyKinds.isEmpty)

    pumpMain(until: { delegate.terminationState == .readyToTerminate }, "遅延終了の完了")
    XCTAssertEqual(replies, [true], "reply(true) は 1 回だけ呼ばれる")
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateNow)
    XCTAssertNil(
      try wc.harnessConversationStore.loadConversation(id: convId.uuidString).closure,
      "アプリ終了では DB に閉鎖マークを付けない")
  }

  private func assertControlServerAlive(
    for wc: WindowController, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(
      ControlServer.shared.target === wc, "確認キャンセル時は ControlServer を維持", file: file, line: line)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: ControlServer.shared.socketPath),
      file: file, line: line)
  }

  private func assertControlServerStoppedSynchronously() {
    XCTAssertNil(ControlServer.shared.target, "終了確定直後に ControlServer を同期停止する")
    ControlServer.shared.queue.sync {}
    XCTAssertFalse(FileManager.default.fileExists(atPath: ControlServer.shared.socketPath))
  }

  func testWindowControllerDeinitReleasesExclusiveDBLockAndSignalsLiveProcess() throws {
    let dir = TestScratch.caseDir
    let termFlag = dir.appendingPathComponent("deinit-term").path
    let allow = dir.appendingPathComponent("deinit-allow").path
    let pidPath = dir.appendingPathComponent("deinit.pid").path
    defer { FileManager.default.createFile(atPath: allow, contents: Data()) }

    let script = try HarnessEngineTests.makeTimedGatedACPScript(
      named: "deinit_gate.py", termFlag: termFlag, allowExit: allow, pidFile: pidPath)
    let longKill = HarnessProcess.Timing(killGrace: 30, drainGrace: 0.2, exitWaitGrace: 1)
    let convId = UUID()
    let childPid: pid_t

    let repoRoot = repo.root
    weak var weakWC: WindowController?
    autoreleasepool {
      do {
        let wc = try restoreWorkspaces([
          WorkspaceState(
            name: "main", rootPath: repoRoot, activeTab: 0,
            tabs: [.harness(cwd: repoRoot, conversationId: convId)])
        ])
        weakWC = wc
        let registry = wc.harnessHubRegistry
        let wsId = wc.current.id
        let store = wc.harnessConversationStore
        let hub = try Support.awaitMain {
          try await registry.openNew(
            Support.makeOptions(
              conversationId: convId.uuidString, cwd: repoRoot, workspaceId: wsId,
              workspaceRootPath: repoRoot,
              launcher: { _ in
                .init(executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
              },
              store: store, processTiming: longKill))
        }
        wc.current.tabs[0].harnessBody?.attachHub(hub)
      } catch {
        XCTFail("セットアップ失敗: \(error)")
      }
    }
    childPid = try HarnessTestSupport.waitForPid(atPath: pidPath)
    defer { _ = kill(childPid, SIGKILL) }
    nextTurn()
    XCTAssertNil(weakWC, "WindowController が deinit されている")

    let reopened = HarnessConversationStore.open(pruneOnOpen: false)
    defer { reopened.close() }
    XCTAssertTrue(reopened.isAvailable, "deinit 後の明示 close() で排他ロックが即解放される")
    pumpMain(
      until: { FileManager.default.fileExists(atPath: termFlag) },
      "deinit の安全網で SIGTERM が届く")

    FileManager.default.createFile(atPath: allow, contents: Data())
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(childPid))
  }

  func testQuitWaitsForTheTerminalsToStop() throws {
    let terminals = TabTerminalsFake()
    let gate = AsyncGate()
    terminals.stopping = { _ = await gate.wait() }
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      terminals: terminals)
    defer { wc.finalizeHarnessForTermination() }
    let delegate = AppDelegate.failingOnConfirmation()
    var replies: [Bool] = []
    delegate.replyToShouldTerminate = { replies.append($0) }

    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateLater)
    pumpMain(until: { gate.hasEntered }, "端末を止め始めない")
    XCTAssertTrue(holds(for: 0.2) { replies.isEmpty }, "端末が止まる前に終了を確定している")

    gate.release()
    pumpMain(until: { !replies.isEmpty }, "端末が止まっても、終了が確定しない")
    XCTAssertEqual(replies, [true])
  }

  func testQuittingForAnUpdateLeavesTheTerminalsWithoutConfirmation() throws {
    let terminals = TabTerminalsFake()
    terminals.needsConfirmQuit = true
    var ends: [String] = []
    terminals.stopping = { ends.append("stop") }
    terminals.leaving = { ends.append("leave") }
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      terminals: terminals)
    defer { wc.finalizeHarnessForTermination() }
    let delegate = AppDelegate.failingOnConfirmation()
    var replies: [Bool] = []
    delegate.replyToShouldTerminate = { replies.append($0) }

    XCTAssertEqual(
      delegate.handleShouldTerminate(for: .update, windowController: wc, jobRunner: nil),
      .terminateLater)

    pumpMain(until: { !replies.isEmpty }, "終了が確定する")
    XCTAssertEqual(ends, ["leave"])
  }

  func testAppDelegateQuitBlocksReentryDuringConfirmationModal() throws {
    let terminals = TabTerminalsFake()
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0,
          tabs: [.harness(cwd: repo.root, conversationId: UUID())])
      ], terminals: terminals)
    defer { wc.finalizeHarnessForTermination() }

    let doc = try wc.current.tabs[0].group.editor.open(repo.url("a.txt"), as: .pinned)
    edit(doc)

    let delegate = AppDelegate.failingOnConfirmation()
    var unsavedCalls = 0
    var reentryInUnsaved: NSApplication.TerminateReply?
    var busyCalls = 0
    var reentryInBusy: NSApplication.TerminateReply?

    delegate.confirmUnsaved = { _, _ in
      unsavedCalls += 1
      if unsavedCalls == 1 {
        XCTAssertEqual(delegate.terminationState, .confirming)
        reentryInUnsaved = delegate.handleShouldTerminate(windowController: wc)
      }
      return false
    }
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateCancel)
    XCTAssertEqual(reentryInUnsaved, .terminateCancel, "未保存モーダル中の再入を遮断する")
    XCTAssertEqual(unsavedCalls, 1)
    XCTAssertEqual(delegate.terminationState, .idle, "キャンセル後は .idle へ戻る")

    delegate.confirmUnsaved = { _, _ in true }
    terminals.needsConfirmQuit = true
    delegate.confirmBusy = { _, _ in
      busyCalls += 1
      if busyCalls == 1 {
        XCTAssertEqual(delegate.terminationState, .confirming)
        reentryInBusy = delegate.handleShouldTerminate(windowController: wc)
      }
      return false
    }
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateCancel)
    XCTAssertEqual(reentryInBusy, .terminateCancel, "稼働中モーダル中の再入を遮断する")
    XCTAssertEqual(busyCalls, 1)
    XCTAssertEqual(delegate.terminationState, .idle, "キャンセル後は .idle へ戻る")
    XCTAssertFalse(wc.isTerminatingHarness, "キャンセル後は終了確定状態にならない")
  }

  func testHarnessCloseGateAlertsAndShouldProceed() {
    for language in [Language.ja, .en] {
      let term = HarnessCloseGate.quitAlert([.terminal], language: language)
      let harness = HarnessCloseGate.quitAlert([.harness], language: language)
      let both = HarnessCloseGate.quitAlert([.terminal, .harness], language: language)
      XCTAssertEqual(Set([term.messageText, harness.messageText, both.messageText]).count, 3)
      for alert in [term, harness, both] {
        XCTAssertEqual(alert.buttons.count, 2)
        XCTAssertEqual(alert.buttons[1].keyEquivalent, "\u{1b}", "Esc はキャンセル")
      }

      let tabAlert = HarnessCloseGate.closeAlert(count: 1, scope: .tab, language: language)
      let wsOne = HarnessCloseGate.closeAlert(count: 1, scope: .workspace, language: language)
      let wsMany = HarnessCloseGate.closeAlert(count: 2, scope: .workspace, language: language)
      XCTAssertNotEqual(wsOne.messageText, wsMany.messageText)
      XCTAssertTrue(wsMany.messageText.contains("2"), "複数件は %lld が展開される: \(wsMany.messageText)")
      XCTAssertFalse(wsMany.messageText.contains("%lld"), "未展開書式を残さない")
      for alert in [tabAlert, wsOne, wsMany] {
        XCTAssertEqual(alert.buttons.count, 2)
        XCTAssertTrue(alert.buttons[0].hasDestructiveAction)
        XCTAssertEqual(alert.buttons[1].keyEquivalent, "\u{1b}", "Esc はキャンセル")
      }
    }

    XCTAssertTrue(HarnessCloseGate.shouldProceed(.alertFirstButtonReturn))
    XCTAssertFalse(HarnessCloseGate.shouldProceed(.alertSecondButtonReturn))
  }
}

extension AppDelegate {
  static func failingOnConfirmation(
    file: StaticString = #filePath, line: UInt = #line
  ) -> AppDelegate {
    let delegate = AppDelegate()
    delegate.confirmUnsaved = { documents, _ in
      XCTFail("未保存の確認が出る: \(documents.count) 件", file: file, line: line)
      return false
    }
    delegate.confirmBusy = { kinds, _ in
      XCTFail("動いているものの確認が出る: \(kinds)", file: file, line: line)
      return false
    }
    return delegate
  }

  func handleShouldTerminate(
    windowController: WindowController?
  ) -> NSApplication.TerminateReply {
    handleShouldTerminate(for: .quit, windowController: windowController, jobRunner: nil)
  }
}
