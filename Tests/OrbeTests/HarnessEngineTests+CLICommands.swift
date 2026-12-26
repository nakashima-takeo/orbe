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

  private func shownDeliveries(_ hub: HarnessHub) -> [[String]] {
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

    for text in ["A", "B", " /unlisted x", "/y", "C"] { hub.submitHuman(text) }
    try finishFirstTurn(of: hub)
    Support.waitForOutcomes(in: hub, atLeast: 5)

    XCTAssertEqual(
      shownDeliveries(hub), [["!permission gate"], ["A", "B"], [" /unlisted x"], ["/y"], ["C"]])
    XCTAssertEqual(Array(log.texts.suffix(3)), ["/unlisted x", "/y", "C"])
  }

  func testQueuedInputsStayListedUntilTheirOwnTurnStarts() throws {
    let hub = try startHubHoldingFirstTurn(log: HarnessPromptLog())
    defer { Support.shutdown(hub) }
    for text in ["A", "/x", "B"] { hub.submitHuman(text) }
    var listed = [hub.queuedHumanInputs]
    let observer = hub.addObserver { [weak hub] _ in
      if let inputs = hub?.queuedHumanInputs, listed.last != inputs { listed.append(inputs) }
    }
    defer { hub.removeObserver(observer) }

    try finishFirstTurn(of: hub)
    Support.waitForOutcomes(in: hub, atLeast: 4)

    XCTAssertEqual(listed, [["A", "/x", "B"], ["/x", "B"], ["B"], []])
  }

  func testChildReportThatArrivedEarlierIsDeliveredBeforeSlashInput() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    defer { Support.shutdown(hub) }
    let spawn = try Support.toolLine("Agent", ["role": "worker", "prompt": "!say 子の報告"])
    hub.submitHuman(spawn + "\n!permission gate")
    _ = try Support.waitForPermission(in: hub, title: "gate")
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 1)

    hub.submitHuman("/x")
    try finishFirstTurn(of: hub)
    Support.waitForOutcomes(in: hub, atLeast: 3)

    XCTAssertEqual(Array(shownDeliveries(hub).dropFirst()), [["子の報告"], ["/x"]])
  }

  func testInterruptNoticeWaitsForNextOrdinaryInputWhenSlashInputComesFirst() throws {
    let log = HarnessPromptLog()
    let hub = try startHub(kind: .claude, log: log)
    defer { Support.shutdown(hub) }
    hub.submitHuman("!hang")
    pumpMain(until: { log.texts.count == 1 }, timeout: Support.timeout, "1 回目が CLI に届く")
    hub.interrupt()
    Support.waitForOutcomes(in: hub, atLeast: 1)

    hub.submitHuman("/compact")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(log.texts.last, "/compact")

    hub.submitHuman("続き")
    Support.waitForOutcomes(in: hub, atLeast: 3)
    let notice = HarnessMessages.notice(cause: .interrupt).text
    XCTAssertEqual(log.texts.last?.contains(notice), true)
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
