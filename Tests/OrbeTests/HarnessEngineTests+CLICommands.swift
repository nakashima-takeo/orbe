import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  private struct PromptLog {
    let path = TestScratch.caseDir.appendingPathComponent("prompts.jsonl").path

    var texts: [String] {
      let data = FileManager.default.contents(atPath: path) ?? Data()
      return data.split(separator: 0x0A).compactMap {
        HarnessJSONValue.parse(line: Data($0))?["text"]?.stringValue
      }
    }
  }

  private func startHub(
    kind: HarnessAgentKind, commands: String? = nil, log: PromptLog,
    store: HarnessConversationStore? = nil
  ) throws -> HarnessHub {
    let arguments =
      ["--dump-prompts", log.path] + (commands.map { ["--commands-json", $0] } ?? [])
    return try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: kind, launcher: Support.fakeLauncher(defaultArgs: arguments), store: store))
    }
  }

  private func shownDeliveries(_ hub: HarnessHub) -> [[String]] {
    Support.deliveredItems(in: hub, sessionId: "s1").map { $0.map(\.shown) }
  }

  func testSlashInputsQueuedDuringTurnAreDeliveredAloneInOrder() throws {
    let log = PromptLog()
    let hub = try startHub(kind: .claude, log: log)
    defer { Support.shutdown(hub) }
    hub.submitHuman("!permission gate")
    _ = try Support.waitForPermission(in: hub, title: "gate")

    for text in ["A", "B", " /unlisted x", "/y", "C"] { hub.submitHuman(text) }
    XCTAssertEqual(hub.queuedHumanInputs, ["A", "B", " /unlisted x", "/y", "C"])
    var queued: [[String]] = []
    let observer = hub.addObserver { [weak hub] _ in
      if let inputs = hub?.queuedHumanInputs, queued.last != inputs { queued.append(inputs) }
    }
    defer { hub.removeObserver(observer) }
    let inquiry = try XCTUnwrap(hub.currentInquiry)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: 5)

    XCTAssertEqual(
      shownDeliveries(hub), [["!permission gate"], ["A", "B"], [" /unlisted x"], ["/y"], ["C"]])
    XCTAssertEqual(log.texts.count, 5)
    XCTAssertEqual(Array(log.texts.suffix(3)), ["/unlisted x", "/y", "C"])
    XCTAssertEqual(
      queued,
      [
        ["A", "B", " /unlisted x", "/y", "C"], [" /unlisted x", "/y", "C"], ["/y", "C"], ["C"], [],
      ],
      "予約入力は、届けた分だけ減る")
  }

  func testInterruptNoticeWaitsForNextOrdinaryInputWhenSlashInputComesFirst() throws {
    let log = PromptLog()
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
    XCTAssertEqual(
      Support.deliveredItems(in: hub, sessionId: "s1").last?.map(\.kind), [.notice, .human])
    XCTAssertEqual(log.texts.last?.contains("その時点で未完了だった処理と待機は終了しました"), true)
  }

  func testStoredListIsUsedUntilConnectionReceivesItsOwn() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    store.updateCLICommands(
      [.init(name: "$deploy", description: "")], kind: .codex, cwd: TestScratch.caseDir.path)
    let log = PromptLog()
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

  func testHandoffRewritesSlashInputForTheNewCLI() throws {
    let log = PromptLog()
    let hub = try startHub(
      kind: .claude, commands: #"[{"name":"$deploy","description":""}]"#, log: log)
    defer { Support.shutdown(hub) }
    XCTAssertEqual(hub.rootSession.cliCommands.map(\.invocation), ["/$deploy"])

    _ = try Support.awaitMain { await hub.handoffRoot(to: .codex) }
    XCTAssertEqual(hub.rootSession.cliCommands.map(\.invocation), ["$deploy"])
    hub.submitHuman("/deploy")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(log.texts, ["$deploy"])
  }
}
