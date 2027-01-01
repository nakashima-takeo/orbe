import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessTabRestoreTests {
  private func open(
    _ conversation: UUID, in folder: String, connecting: @escaping () throws -> Void = {}
  ) throws -> (WindowController, WorkspaceTab) {
    try writeWorkspaces(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: folder, activeTab: 0, tabs: [.terminal(cwd: folder)]),
          WorkspaceState(
            name: "other", rootPath: folder, activeTab: 0,
            tabs: [.harness(cwd: folder, conversationId: conversation)]),
        ]))
    let wc = WindowController(
      window: OrbeWindowFake(),
      harnessResumeConnector: { saved, _, _, registry in
        try connecting()
        return try await registry.openResumed(
          conversationId: saved.id, options: Support.makeResumeOptions())
      }, terminals: TabTerminalsFake())
    addTeardownBlock { @MainActor in
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let tab = try XCTUnwrap(wc.store.tab(forHarnessConversationId: conversation))
    XCTAssertTrue(tab.isDormant, "前提: 休眠している")
    return (wc, tab)
  }

  private func seed(_ id: UUID, in folder: String) {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    seedConversation(in: store, id: id, cwd: folder)
  }

  private func send(
    _ text: String, to tab: WorkspaceTab, in wc: WindowController
  ) throws -> SendInstructionReply {
    let started = try wc.session.controlSendInstruction(
      SendInstructionRequest(tabId: tab.id, text: text, requestId: UUID()))
    return try Support.awaitMain { await started.finish(.observing()) }
  }

  private func hub(of tab: WorkspaceTab) throws -> HarnessHub {
    guard case .live(let hub)? = tab.harnessBody?.binding else {
      throw HarnessHubError.hubClosed
    }
    return hub
  }

  private func assertRefuses(
    _ text: String, _ tab: WorkspaceTab, in wc: WindowController, line: UInt = #line
  ) {
    XCTAssertFalse(tab.acceptsInstruction, line: line)
    XCTAssertThrowsError(try send(text, to: tab, in: wc), line: line) {
      XCTAssertEqual(($0 as? ControlError)?.code, -32000, line: line)
    }
  }

  func testAnInstructionResumesASavedConversationWithoutSelectingIt() throws {
    let folder = try makeDir("resumed")
    let conversation = UUID()
    seed(conversation, in: folder)
    let (wc, tab) = try open(conversation, in: folder)
    let selected = try XCTUnwrap(wc.activeTab)
    XCTAssertTrue(tab.acceptsInstruction)

    let started = try wc.session.controlSendInstruction(
      SendInstructionRequest(tabId: tab.id, text: "!say 続き", requestId: UUID()))
    XCTAssertEqual(started.ifInterrupted, SendInstructionReply(outcome: .unknown))
    assertRefuses("!say 接続中", tab, in: wc)
    XCTAssertEqual(
      try Support.awaitMain { await started.finish(.observing()) },
      SendInstructionReply(outcome: .sent))
    let hub = try hub(of: tab)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("続き"))
    XCTAssertFalse(Support.messages(in: hub, sessionId: "s1").contains("接続中"))
    XCTAssertTrue(wc.activeTab === selected)
    XCTAssertEqual(wc.activeWorkspace, 0)

    let completion = try XCTUnwrap(tab.agentStatus)
    XCTAssertEqual(completion.state, "done")
    let read = MarkReadRequest(
      tabId: tab.id, stateChangedAt: RemoteTimestamp(completion.stateChangedAt))
    for _ in 1...2 {
      XCTAssertEqual(try wc.session.controlMarkRead(read), MarkReadReply(outcome: .read))
      XCTAssertEqual(tab.agentState, "idle")
    }

    XCTAssertEqual(
      try send("!permission deploy", to: tab, in: wc), SendInstructionReply(outcome: .sent))
    _ = try Support.waitForPermission(in: hub, title: "deploy")
    assertRefuses("!say 確認待ち", tab, in: wc)
  }

  func testAnInstructionThatCouldNotBeSentIsNotSentByALaterConnection() throws {
    let folder = try makeDir("failing")
    let conversation = UUID()
    seed(conversation, in: folder)
    let failure = LockedBox<HarnessHubError?>(.hubClosed)
    let (wc, tab) = try open(conversation, in: folder) {
      if let error = failure.get() { throw error }
    }

    XCTAssertEqual(
      try send("!say 最初", to: tab, in: wc),
      SendInstructionReply(
        outcome: .failed,
        message: HarnessConnectFailure.from(HarnessHubError.hubClosed).localizedMessage(.ja)))
    XCTAssertNil(tab.agentState)
    XCTAssertTrue(try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake).played.isEmpty)
    XCTAssertNil(tab.harnessBody?.pendingFirstInput)
    XCTAssertEqual(tab.harnessBody?.stash.items, [])

    failure.set(nil)
    XCTAssertTrue(tab.acceptsInstruction)
    XCTAssertEqual(
      try send("!say 次", to: tab, in: wc), SendInstructionReply(outcome: .sent))
    let hub = try hub(of: tab)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("次"))
    XCTAssertFalse(Support.messages(in: hub, sessionId: "s1").contains("最初"))
  }

  func testAnInstructionIsNotSentToAConversationThatAJobTookWhileConnecting() throws {
    let folder = try makeDir("taken")
    let conversation = UUID()
    seed(conversation, in: folder)
    let (wc, tab) = try open(conversation, in: folder)
    let started = try wc.session.controlSendInstruction(
      SendInstructionRequest(tabId: tab.id, text: "!say 続き", requestId: UUID()))
    XCTAssertNotNil(tab.harnessBody?.pendingFirstInput, "前提: 接続を待っている")

    wc.session.isUsedByJobRun = { $0 == conversation }
    wc.session.rebindConversation(conversation)

    XCTAssertEqual(
      try Support.awaitMain { await started.finish(.observing()) },
      SendInstructionReply(outcome: .failed, message: "接続が取り消されました。"))
    XCTAssertEqual(tab.harnessBody?.isAwaitingJob, true)
    XCTAssertNil(tab.harnessBody?.pendingFirstInput)
    XCTAssertEqual(tab.harnessBody?.stash.items, [])
  }

  func testAConversationThatCannotBeReadGivesTheReason() throws {
    let folder = try makeDir("unreadable")
    let (missing, corrupt) = (UUID(), UUID())
    seed(corrupt, in: folder)
    try SQLiteDatabase(url: harnessConversationsFolder().appendingPathComponent("db.sqlite")).run(
      "UPDATE entries SET payload_json = '{\"type\":\"unknown\"}' WHERE conversation_id = ?",
      [.text(corrupt.uuidString)])
    for (conversation, reason) in [
      (missing, "この会話は保存されていません。"), (corrupt, "この会話の保存データが破損しているため読み込めません。"),
    ] {
      let (wc, tab) = try open(conversation, in: folder)
      XCTAssertEqual(
        try send("!say 続き", to: tab, in: wc),
        SendInstructionReply(outcome: .failed, message: reason))
      XCTAssertNil(tab.harnessBody?.pendingFirstInput, reason)
      XCTAssertEqual(tab.harnessBody?.stash.items, [], reason)
      assertRefuses("!say 続き", tab, in: wc)
      wc.session.finalizeHarnessForTermination()
    }

    let blocker = HarnessConversationStore.open(pruneOnOpen: false)
    defer { blocker.close() }
    let (wc, tab) = try open(UUID(), in: folder)
    let locked = try send("!say 続き", to: tab, in: wc)
    XCTAssertEqual(locked.outcome, .failed)
    XCTAssertEqual(locked.message?.hasPrefix("保存先の会話データベースを開けませんでした。"), true)
  }

  func testAnInstructionToARepositoryThatIsNotTrustedIsNotSentAfterItIsTrusted() throws {
    let library = try TempGitRepo(name: "library")
    let conversation = UUID()
    seed(conversation, in: library.root)
    let (wc, tab) = try open(conversation, in: library.root)
    wc.harnessConfigStore.workspaceRoots = { [] }

    let reply = try send("!say 最初", to: tab, in: wc)

    XCTAssertEqual(reply.outcome, .failed)
    XCTAssertEqual(reply.message?.contains("設定の「リポジトリの信頼」で信頼できます。"), true)
    XCTAssertNil(tab.harnessBody?.pendingFirstInput)
    try Support.trust(library.root, in: wc.harnessConfigStore)
    XCTAssertEqual(
      try send("!say 次", to: tab, in: wc), SendInstructionReply(outcome: .sent))
    let hub = try hub(of: tab)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertFalse(Support.messages(in: hub, sessionId: "s1").contains("最初"))
  }
}
