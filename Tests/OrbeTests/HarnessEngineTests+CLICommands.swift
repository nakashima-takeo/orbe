import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  private func startHub(
    kind: HarnessAgentKind, log: HarnessPromptLog, store: HarnessConversationStore? = nil
  ) throws -> HarnessHub {
    try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: kind, launcher: Support.fakeLauncher(defaultArgs: log.launchArguments),
          store: store))
    }
  }

  func shownDeliveries(_ hub: HarnessHub) -> [[String]] {
    Support.deliveredItems(in: hub, sessionId: "s1").map { $0.map(\.shown) }
  }

  private func startHubHoldingFirstTurn(log: HarnessPromptLog) throws -> HarnessHub {
    let hub = try startHub(kind: .claude, log: log)
    hub.submitHuman("!permission gate")
    _ = try Support.waitForPermission(in: hub, title: "gate")
    return hub
  }

  private func finishFirstTurn(of hub: HarnessHub) throws {
    let inquiry = try XCTUnwrap(hub.currentInquiry)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
  }

  func testSlashInputsQueuedDuringTurnAreDeliveredAloneInOrder() throws {
    let log = HarnessPromptLog()
    let hub = try startHubHoldingFirstTurn(log: log)
    defer { Support.shutdown(hub) }

    for text in ["A", "B", " /unlisted x \n", "/y", "C"] { hub.submitHuman(text) }
    try finishFirstTurn(of: hub)
    Support.waitForOutcomes(in: hub, atLeast: 5)

    XCTAssertEqual(
      shownDeliveries(hub), [["!permission gate"], ["A", "B"], [" /unlisted x \n"], ["/y"], ["C"]])
    XCTAssertEqual(Array(log.texts.suffix(3)), ["/unlisted x", "/y", "C"])
  }

  func testQueuedInputsStayListedUntilTheirOwnTurnStarts() throws {
    let hub = try startHubHoldingFirstTurn(log: HarnessPromptLog())
    defer { Support.shutdown(hub) }
    for text in ["A", "/x", "B"] { hub.submitHuman(text) }
    var listed = [hub.queuedHumanInputs.map(\.shown)]
    let observer = hub.addObserver { [weak hub] _ in
      if let inputs = hub?.queuedHumanInputs.map(\.shown), listed.last != inputs {
        listed.append(inputs)
      }
    }
    defer { hub.removeObserver(observer) }

    try finishFirstTurn(of: hub)
    Support.waitForOutcomes(in: hub, atLeast: 4)

    XCTAssertEqual(listed, [["A", "/x", "B"], ["/x", "B"], ["B"], []])
  }

  func testChildReportThatArrivedEarlierIsDeliveredBeforeSlashInput() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    defer { Support.shutdown(hub) }
    let spawn = try Support.toolLine("Agent", ["agent": "worker", "prompt": "!say 子の報告"])
    hub.submitHuman(spawn + "\n!permission gate")
    _ = try Support.waitForPermission(in: hub, title: "gate")
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 1)

    hub.submitHuman("/x")
    try finishFirstTurn(of: hub)
    Support.waitForOutcomes(in: hub, atLeast: 3)

    XCTAssertEqual(Array(shownDeliveries(hub).dropFirst()), [["子の報告"], ["/x"]])
  }

  func testInterruptNoticeWaitsForNextOrdinaryInputAcrossSlashInputAndRestart() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let log = HarnessPromptLog()
    let launcher = Support.fakeLauncher(defaultArgs: log.launchArguments)
    let id = UUID().uuidString
    var hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(conversationId: id, launcher: launcher))
    }
    func deliver(_ text: String) -> String? {
      let next = Support.outcomeCount(in: hub) + 1
      hub.submitHuman(text)
      Support.waitForOutcomes(in: hub, atLeast: next)
      return log.texts.last
    }
    func interruptThenDeliverSlashInput() {
      let next = Support.outcomeCount(in: hub) + 1
      hub.submitHuman("!hang")
      pumpMain(
        until: { log.texts.last?.contains("!hang") == true }, timeout: Support.timeout,
        "中断対象の発言が CLI に届く")
      hub.interrupt()
      Support.waitForOutcomes(in: hub, atLeast: next)
      XCTAssertEqual(deliver("/compact"), "/compact")
    }
    func restart() throws {
      Support.awaitMainVoid { await registry.shutdown(conversationId: id) }
      hub = try Support.awaitMain {
        try await registry.openResumed(
          conversationId: id, options: Support.makeResumeOptions(launcher: launcher))
      }
    }
    let notice = HarnessMessages.notice(cause: .interrupt, steeredInputs: []).text

    interruptThenDeliverSlashInput()
    XCTAssertEqual(deliver("続き")?.contains(notice), true)

    interruptThenDeliverSlashInput()
    try restart()
    XCTAssertEqual(deliver("再開")?.contains(notice), true, "再起動しても、残した通知が届く")

    XCTAssertEqual(deliver("/compact"), "/compact")
    try restart()
    XCTAssertEqual(deliver("続行"), "続行", "届いた通知を、再起動の後にもう一度届けない")
  }

  func testReportHeldBackBySlashInputIsDeliveredAfterForcedTermination() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let id = UUID().uuidString
    let savedAt = Date(timeIntervalSince1970: 1_800_000_000)
    let report = HarnessMessages.childDone(childId: "s2", agent: nil, body: "子の報告", group: nil)
    let human = { (text: String) in
      HarnessEntry.delivered(items: [.init(from: HarnessMessages.humanMessage(text))])
    }
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id, cwd: TestScratch.caseDir.path,
          workspaceId: Support.defaultWorkspaceId, workspaceRootPath: TestScratch.caseDir.path,
          title: "", createdAt: savedAt, updatedAt: savedAt, clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
              model: nil, agentSessionId: "a1", startSeq: 0,
              newEntries: [
                human("A"), .undelivered(items: [report]), .cancelled(cause: .exit, waits: []),
                human("/x"),
              ])
          ])))

    let hub = try Support.awaitMain {
      try await registry.openResumed(conversationId: id, options: Support.makeResumeOptions())
    }
    hub.submitHuman("続き")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertEqual(
      Support.deliveredItems(in: hub, sessionId: "s1").last?.map(\.kind),
      [.childDone, .notice, .human])
  }

  func testStoredListIsUsedUntilConnectionReceivesItsOwn() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    store.updateCLICommands(
      [.init(name: "$deploy", description: "")], kind: .codex, cwd: TestScratch.caseDir.path)
    let log = HarnessPromptLog()
    let hub = try startHub(kind: .codex, log: log, store: store)
    defer { Support.shutdown(hub) }

    hub.submitHuman("/deploy prod")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(log.texts, ["$deploy prod"])
    XCTAssertEqual(shownDeliveries(hub), [["/deploy prod"]])

    hub.submitHuman(#"!commands-update [{"name":"$other","description":""}]"#)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    hub.submitHuman("/deploy prod")
    hub.submitHuman("/other")
    Support.waitForOutcomes(in: hub, atLeast: 4)
    XCTAssertEqual(Array(log.texts.suffix(2)), ["/deploy prod", "$other"])
    XCTAssertEqual(
      store.loadCLICommands(kind: .codex, cwd: TestScratch.caseDir.path).map(\.name), ["$other"])
  }
}
