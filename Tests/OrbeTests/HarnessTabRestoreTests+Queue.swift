import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessTabRestoreTests {
  private struct Opened {
    let wc: WindowController
    let body: HarnessTabBody
    let hub: HarnessHub

    var saved: [String] {
      wc.session.queuedInstructions.instructions(of: .harness(body.conversationId)).map(\.text)
    }

    @MainActor func id(of shown: String) throws -> UUID {
      try XCTUnwrap(body.queuedInputs.first { $0.shown == shown }?.id, shown)
    }

    @MainActor var delivered: [[String]] {
      Support.deliveredItems(in: hub, sessionId: "s1").map { items in
        items.filter(\.kind.isUserInput).map(\.shown)
      }
    }

    @MainActor func quit() {
      wc.session.finalizeHarnessForTermination()
      Support.shutdownAll(wc.harnessHubRegistry)
    }
  }

  private func openSaved(_ conversation: UUID, in folder: String) throws -> Opened {
    try writeWorkspaces(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: folder, activeTab: 0,
            tabs: [
              .terminal(cwd: folder), .harness(cwd: folder, conversationId: conversation),
            ])
        ]))
    let wc = WindowController(
      window: OrbeWindowFake(),
      harnessResumeConnector: { saved, _, _, registry in
        try await registry.openResumed(
          conversationId: saved.id,
          options: Support.makeResumeOptions(
            launcher: Support.fakeLauncher(defaultArgs: ["--steering"])))
      }, terminals: TabTerminalsFake())
    let tab = try XCTUnwrap(wc.store.tab(forHarnessConversationId: conversation))
    let body = try XCTUnwrap(tab.harnessBody)
    wc.session.select(.tab(tab))
    var connected: HarnessHub?
    pumpMain(
      until: {
        if case .live(let hub) = body.binding { connected = hub }
        return connected != nil
      }, "会話につながる")
    let opened = Opened(wc: wc, body: body, hub: try XCTUnwrap(connected))
    addTeardownBlock { @MainActor in opened.quit() }
    return opened
  }

  private func seededConversation(in folder: String) -> UUID {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let id = UUID()
    seedConversation(in: store, id: id, cwd: folder)
    return id
  }

  func testInputsQueuedBeforeReopeningAreSentAfterTheNextTurn() throws {
    let folder = try makeDir("queued")
    let conversation = seededConversation(in: folder)
    let queued = ["!say 1 件目", "!say 2 件目"]
    let before = try openSaved(conversation, in: folder)
    Support.startSteerableTurn("!hang", in: before.hub)
    for text in queued { before.hub.submitHuman(text) }
    let ids = before.body.queuedInputs.map(\.id)
    before.quit()

    let after = try openSaved(conversation, in: folder)
    XCTAssertEqual(after.body.queuedInputs.map(\.shown), queued)
    XCTAssertEqual(after.body.queuedInputs.map(\.id), ids)
    nextTurn()
    XCTAssertFalse(after.hub.hasRunningTurn, "つないだだけでは送らない")

    after.hub.submitHuman("!say 新しい指示")
    pumpMain(until: { after.body.queuedInputs.isEmpty }, "次のターンの後に送る")
    XCTAssertEqual(after.delivered.suffix(2), [["!say 新しい指示"], queued])
    XCTAssertEqual(after.saved, [])
  }

  func testARestoredInputCanBeCancelledOrSentWithoutWaitingForATurn() throws {
    let folder = try makeDir("restored")
    let conversation = seededConversation(in: folder)
    QueuedInstructionStore().replace(
      .harness(conversation),
      with: ["!say 取り消す", "!say 送る"].map { QueuedInstruction(id: UUID(), text: $0) })
    let opened = try openSaved(conversation, in: folder)

    let cancelled = try opened.id(of: "!say 取り消す")
    XCTAssertTrue(opened.body.cancelQueued(cancelled))
    XCTAssertFalse(opened.body.cancelQueued(cancelled))
    XCTAssertEqual(opened.saved, ["!say 送る"])

    let stream = try XCTUnwrap(opened.wc.harnessHost(of: opened.body)?.streamModel)
    XCTAssertTrue(stream.sendsQueuedInputByReturn)
    stream.sendNow(try opened.id(of: "!say 送る"))
    XCTAssertEqual(opened.saved, [])
    Support.waitForOutcomes(in: opened.hub, atLeast: 1)
    XCTAssertEqual(opened.delivered, [["!say 送る"]])
  }

  func testAnInputBeingHandedToTheCLIIsNotSavedUnlessItIsDeclined() throws {
    let folder = try makeDir("steering")
    let opened = try openSaved(seededConversation(in: folder), in: folder)
    let gate = TestScratch.caseDir.appendingPathComponent("gate").path
    let (declined, waiting) = ("!steer error", "!say 待つ")
    Support.startSteerableTurn("!await-file \(gate)", in: opened.hub)
    for text in [declined, waiting] { opened.hub.submitHuman(text) }
    XCTAssertEqual(opened.saved, [declined, waiting])

    let id = try opened.id(of: declined)
    opened.body.sendQueuedNow(id)
    XCTAssertEqual(opened.saved, [waiting])
    XCTAssertFalse(opened.body.cancelQueued(id))
    XCTAssertEqual(opened.body.queuedInputs.map(\.shown), [declined, waiting])

    pumpMain(until: { opened.saved == [declined, waiting] }, "CLI が受け取らなかった")
    XCTAssertTrue(opened.body.cancelQueued(id))
    XCTAssertEqual(opened.saved, [waiting])
    XCTAssertTrue(FileManager.default.createFile(atPath: gate, contents: nil))
    pumpMain(until: { opened.saved.isEmpty }, "次のターンで送る")
  }

  func testAnInputSentNowDuringAPermissionStaysInTheQueue() throws {
    let folder = try makeDir("permission")
    let conversation = seededConversation(in: folder)
    let (cancelled, kept) = ("!say 取り消す", "!say 残す")
    let before = try openSaved(conversation, in: folder)
    Support.startSteerableTurn("!permission gate", in: before.hub)
    _ = try Support.waitForPermission(in: before.hub, title: "gate")
    for text in [cancelled, kept] {
      before.hub.submitHuman(text)
      before.body.sendQueuedNow(try before.id(of: text))
    }
    XCTAssertEqual(before.saved, [cancelled, kept])

    XCTAssertTrue(before.body.cancelQueued(try before.id(of: cancelled)))
    XCTAssertEqual(before.saved, [kept])
    before.quit()

    let after = try openSaved(conversation, in: folder)
    XCTAssertEqual(after.body.queuedInputs.map(\.shown), [kept])
  }

  func testAnInputSentNowDuringAPermissionReachesTheCLIOnceWhenThePermissionEnds() throws {
    for isAnswered in [true, false] {
      let name = isAnswered ? "回答した" : "CLI が取り消した"
      let folder = try makeDir("permission-\(isAnswered)")
      let opened = try openSaved(seededConversation(in: folder), in: folder)
      let gate = TestScratch.caseDir.appendingPathComponent("gate-\(isAnswered)").path
      let request =
        (isAnswered ? "!permission gate" : "!permission-cancel \(gate) gate") + "\n!await-steer"
      Support.startSteerableTurn(request, in: opened.hub)
      let inquiry = try Support.waitForPermission(in: opened.hub, title: "gate")
      opened.hub.submitHuman("!say 次")
      opened.body.sendQueuedNow(try opened.id(of: "!say 次"))

      if isAnswered {
        try opened.hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
      } else {
        XCTAssertTrue(FileManager.default.createFile(atPath: gate, contents: nil))
      }
      Support.waitForOutcomes(in: opened.hub, atLeast: 1)

      XCTAssertEqual(opened.delivered, [[request], ["!say 次"]], name)
      XCTAssertEqual(opened.saved, [], name)
      XCTAssertFalse(opened.hub.hasRunningTurn, name)
      opened.quit()
    }
  }

  func testAnInterruptedQueueReturnsToTheComposerWithoutRemainingInTheSavedOne() throws {
    let folder = try makeDir("interrupted")
    let opened = try openSaved(seededConversation(in: folder), in: folder)
    let stream = try XCTUnwrap(opened.wc.harnessHost(of: opened.body)?.streamModel)
    Support.startSteerableTurn("!hang", in: opened.hub)
    opened.hub.submitHuman("!say 次")
    XCTAssertEqual(opened.saved, ["!say 次"])

    stream.interruptConversation()

    XCTAssertEqual(stream.composer.draft, "!say 次")
    XCTAssertEqual(opened.saved, [])
  }

  func testAnInstructionToABusyConversationJoinsItsQueue() throws {
    let folder = try makeDir("remote")
    let conversation = seededConversation(in: folder)
    let opened = try openSaved(conversation, in: folder)
    let session = opened.wc.session
    let tab = try XCTUnwrap(opened.wc.store.tab(forHarnessConversationId: conversation))
    func send(
      _ text: String, queue: Bool? = true, as id: UUID = UUID()
    ) throws -> SendInstructionReply.Outcome {
      try session.controlSendInstruction(
        SendInstructionRequest(tabId: tab.id, text: text, requestId: id, queue: queue)
      ).ifInterrupted.outcome
    }
    func listed() -> [RemoteState.QueuedInstruction] {
      session.controlRemoteState().tabs.first { $0.tabId == tab.id }?.queuedInstructions ?? []
    }
    opened.hub.submitHuman("!permission deploy")
    let inquiry = try Support.waitForPermission(in: opened.hub, title: "deploy")
    opened.hub.submitHuman("!say Mac から")

    let ids = [UUID(), UUID()]
    for (id, text) in zip(ids, ["!say 取り消す", "!say 次"]) {
      XCTAssertEqual(try send(text, as: id), .queued)
    }
    XCTAssertEqual(try send("/model"), .sent)
    XCTAssertThrowsError(try send("/model fake-large")) {
      XCTAssertEqual(($0 as? ControlError)?.code, -32000)
    }
    XCTAssertEqual(listed().map(\.text), ["!say Mac から", "!say 取り消す", "!say 次"])
    XCTAssertEqual(listed().dropFirst().map(\.id), ids)
    XCTAssertEqual(
      try session.controlCancelInstruction(
        CancelInstructionRequest(tabId: tab.id, instructionId: ids[0], requestId: UUID())
      ).outcome, .cancelled)
    XCTAssertThrowsError(try send("!say 頼んでいない", queue: nil))
    session.isUsedByJobRun = { $0 == conversation }
    XCTAssertThrowsError(try send("!say ジョブが使用中"))
    session.isUsedByJobRun = { _ in false }
    XCTAssertEqual(listed().map(\.text), ["!say Mac から", "!say 次"])

    try opened.hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: opened.hub, atLeast: 2)
    XCTAssertEqual(opened.delivered, [["!permission deploy"], ["!say Mac から", "!say 次"]])
    XCTAssertEqual(listed(), [])
  }

  func testTheQueueOfAConversationHeldByAJobIsNotSaved() throws {
    let wc = WindowController(window: OrbeWindowFake())
    for (owner, saved) in [(HarnessConversationOwner.job, [String]()), (.tab, ["!say 次"])] {
      let conversation = UUID()
      let hub = try Support.awaitMain {
        try await HarnessHub.start(
          Support.makeOptions(conversationId: conversation.uuidString, owner: owner))
      }
      defer { Support.shutdown(hub) }
      let body = HarnessTabBody(
        conversationId: conversation, cwd: TestScratch.caseDir.path, binding: .dormant)
      wc.session.wireQueue(of: body)
      body.attachHub(hub)
      Support.startSteerableTurn("!hang", in: hub)
      hub.submitHuman("!say 次")

      XCTAssertEqual(body.queuedInputs.map(\.shown), ["!say 次"], "\(owner)")
      XCTAssertEqual(
        wc.session.queuedInstructions.instructions(of: .harness(conversation)).map(\.text), saved,
        "\(owner)")
    }
  }

  func testTheQueueIsForgottenWhenTheTabCloses() throws {
    let folder = try makeDir("closed")
    let conversation = seededConversation(in: folder)
    QueuedInstructionStore().replace(
      .harness(conversation), with: [QueuedInstruction(id: UUID(), text: "!say 次")])
    let opened = try openSaved(conversation, in: folder)
    XCTAssertEqual(opened.saved, ["!say 次"])

    opened.wc.closeTab(try XCTUnwrap(opened.wc.store.tab(forHarnessConversationId: conversation)))

    XCTAssertEqual(opened.saved, [])
  }
}
