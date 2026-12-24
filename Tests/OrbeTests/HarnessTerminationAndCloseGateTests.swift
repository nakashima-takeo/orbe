import AppKit
import Darwin
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// アプリ終了（`AppDelegate.handleShouldTerminate` の統合 1 回確認・`.terminateLater`・再入・`reply(true)` 1 回保証）、
/// `WindowController.deinit` の排他 DB ロック解放と同期 `SIGTERM`、および `.gesture` タブ閉鎖／workspace 削除の
/// 再評価ループを守る。
///
/// 壊れると何が起きるか。終了確認が二重に出る、常駐 ACP 子プロセスが残ったまま終了する、`reply(true)` が未呼出または
/// 多重呼出になる。`WindowController` 解放後も SQLite `EXCLUSIVE` ロックが残り再起動できない。
/// 閉鎖シート待ち中の兄弟タブ消滅で未保存文書が無警告消失し、あるいは `isConfirmingClose` が固着して閉じられなくなる。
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
    harnessResumeConnector: WindowController.HarnessResumeConnector? = nil
  ) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: active, workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController(
      window: OrbeWindowFake(), harnessResumeConnector: harnessResumeConnector)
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

  /// 未保存→統合 busy（端末のみ・端末とハーネス・ハーネスのみで各 1 回）の順で確認し、キャンセルで `.idle` 維持。
  /// 生存ハブ 0 件なら `.terminateNow`、生存ハブあり（`.idle` 常駐親含む）なら `.terminateLater` で再入抑止し `reply(true)` は 1 回。
  func testAppDelegateQuitConfirmsOnceAndDefersOnlyWhenLiveHubExists() throws {
    let convId = UUID()
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: convId)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let delegate = AppDelegate()
    var unsavedCalls = 0
    var busyKinds: [[HarnessCloseGate.BusyKind]] = []
    var replies: [Bool] = []
    delegate.replyToShouldTerminate = { replies.append($0) }
    ControlServer.shared.start(target: wc)
    ControlServer.shared.queue.sync {}
    defer { ControlServer.shared.stop() }
    assertControlServerAlive(for: wc)

    // 1. 未保存キャンセル → busy 確認は出ず .terminateCancel、ControlServer は停止しない。
    let doc = try wc.current.tabs[0].group.editor.open(repo.url("a.txt"), as: .pinned)
    edit(doc)
    delegate.confirmUnsaved = { _, _ in
      unsavedCalls += 1; return false
    }
    delegate.confirmBusy = { kind, _ in
      busyKinds.append(kind); return false
    }
    delegate.hasTerminalProcessForQuit = { true }
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateCancel)
    XCTAssertEqual(unsavedCalls, 1)
    XCTAssertTrue(busyKinds.isEmpty)
    XCTAssertEqual(delegate.terminationState, .idle)
    assertControlServerAlive(for: wc)

    // 2. 統合確認の 3 種（端末のみ・端末とハーネス・ハーネスのみ）が 1 回だけ呼ばれ、キャンセルで停止しない。
    delegate.confirmUnsaved = { _, _ in true }
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateCancel)
    let (hub, inquiry) = try attachBusyHub(
      to: wc.current.tabs[0], in: wc, workspace: wc.current, permissionTitle: "quit-gate")
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateCancel)
    delegate.hasTerminalProcessForQuit = { false }
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateCancel)
    XCTAssertEqual(busyKinds, [[.terminal], [.terminal, .harness], [.harness]])
    assertControlServerAlive(for: wc)

    // 3. .idle 常駐親のみなら confirmBusy 未呼出のまま .terminateLater → 回収完了で reply(true) 1 回。
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    busyKinds.removeAll()

    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateLater)
    XCTAssertTrue(busyKinds.isEmpty, ".idle 常駐親では確認を出さない")
    XCTAssertTrue(wc.isTerminatingHarness)
    assertControlServerStoppedSynchronously()
    XCTAssertEqual(delegate.terminationState, .shuttingDown)
    // .shuttingDown 中の再入は再確認せず .terminateLater。
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateLater)
    XCTAssertTrue(busyKinds.isEmpty)

    pumpMain(until: { delegate.terminationState == .readyToTerminate }, "遅延終了の完了")
    XCTAssertEqual(replies, [true], "reply(true) は 1 回だけ呼ばれる")
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateNow)
    XCTAssertNil(
      try wc.harnessConversationStore.loadConversation(id: convId.uuidString).closure,
      "アプリ終了では DB に閉鎖マークを付けない")

    // 4. 生存ハブ 0 件の別 AppDelegate は即時 .terminateNow。
    assertImmediateTerminateNow(for: wc)
  }

  private func assertImmediateTerminateNow(for wc: WindowController) {
    let immediate = AppDelegate()
    immediate.confirmUnsaved = { _, _ in true }
    immediate.hasTerminalProcessForQuit = { false }
    XCTAssertEqual(immediate.handleShouldTerminate(windowController: wc), .terminateNow)
    XCTAssertEqual(immediate.terminationState, .readyToTerminate)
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

  /// `WindowController.deinit` が子プロセスへ同期 `SIGTERM` を送り、回収未完のままでも SQLite `EXCLUSIVE` ロックを即解放する。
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

    // 子プロセスが allowExit 待ちで生存中（＝回収タスクが hub を保持中）でも DB ロックが解放済み。
    let reopened = HarnessConversationStore.open(pruneOnOpen: false)
    defer { reopened.close() }
    XCTAssertTrue(reopened.isAvailable, "deinit 後の明示 close() で排他ロックが即解放される")
    pumpMain(
      until: { FileManager.default.fileExists(atPath: termFlag) },
      "deinit の安全網で SIGTERM が届く")

    FileManager.default.createFile(atPath: allow, contents: Data())
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(childPid))
  }

  /// 終了確認モーダル実行中（`.confirming`）に `handleShouldTerminate` が再入しても再確認せず `.terminateCancel` を返し、
  /// キャンセル完了後に `.idle` へ復帰する。
  func testAppDelegateQuitBlocksReentryDuringConfirmationModal() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: UUID())])
    ])
    defer { wc.finalizeHarnessForTermination() }

    let doc = try wc.current.tabs[0].group.editor.open(repo.url("a.txt"), as: .pinned)
    edit(doc)

    let delegate = AppDelegate()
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
    delegate.hasTerminalProcessForQuit = { true }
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

  /// `HarnessCloseGate` のアラート組立（`quitAlert` 3 種出し分け・`closeAlert` 日英 `%lld` 展開・`stashAlert` の件数・
  /// 破壊的アクションのボタン・Esc）と `shouldProceed` の両値を守る。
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
      let stash = HarnessCloseGate.stashAlert(count: 3, language: language)
      XCTAssertTrue(stash.messageText.contains("3"), "失う件数を示す: \(stash.messageText)")
      for alert in [tabAlert, wsOne, wsMany, stash] {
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
  /// ジョブの実行基盤が無いときの終了。
  func handleShouldTerminate(
    windowController: WindowController?
  ) -> NSApplication.TerminateReply {
    handleShouldTerminate(windowController: windowController, jobRunner: nil)
  }
}
