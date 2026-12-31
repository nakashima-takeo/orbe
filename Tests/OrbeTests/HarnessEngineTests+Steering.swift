import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  private func startHub(
    kind: HarnessAgentKind = .claude, adapterArguments: [String] = ["--steering"],
    store: HarnessConversationStore? = nil
  ) throws -> HarnessHub {
    try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: kind, launcher: Support.fakeLauncher(defaultArgs: adapterArguments), store: store))
    }
  }

  private func conversationLog(_ hub: HarnessHub) -> [String] {
    hub.entries(forSession: "s1").compactMap { entry in
      switch entry {
      case .delivered(let items): "利用者: " + items.map(\.shown).joined(separator: "＋")
      case .message(let text): text
      case .tool(let tool): tool.title
      case .outcome(.completed): "完了"
      case .outcome: "\(entry)"
      default: nil
      }
    }
  }

  private func interruptedOutcomes(_ hub: HarnessHub) -> Int {
    hub.entries(forSession: "s1").filter { $0 == .outcome(.cancelled(cause: .interrupt)) }.count
  }

  func testSentNowInputsJoinRunningTurnInTheOrderTheyReachCLI() throws {
    let request = "!say 作業中\n!await-steer\n!await-steer\n!await-steer\n!say 終わり"
    let first = #"""
      !ran 返事
      !commands-update [{"name":"replied","description":""}]
      """#
    for (kind, arguments) in [(HarnessAgentKind.claude, ["--steering"]), (.agy, [])] {
      let hub = try startHub(kind: kind, adapterArguments: arguments)
      defer { Support.shutdown(hub) }
      let connection = try XCTUnwrap(hub.rootSession.connection)
      let gate = TestScratch.caseDir.appendingPathComponent("\(kind.rawValue)-gate").path
      let slow = "!steer after \(gate)"
      Support.startSteerableTurn(request, in: hub)
      for text in [slow, first, "/compact", "次のターン"] { hub.submitHuman(text) }
      pumpMain(
        until: { hub.pendingEntries(forSession: "s1") == [.message(text: "作業中")] },
        timeout: Support.timeout, "\(kind): 文章を書いている途中")

      try Support.sendNow(first, in: hub)
      XCTAssertTrue(
        sleepUntil(Support.timeout) {
          connection.latestAvailableCommands?.contains { $0.name == "replied" } == true
        }, "\(kind): 受理と返事が、どちらも画面側の処理を待っている")
      pumpMain(
        until: { self.conversationLog(hub).last == "返事" }, timeout: Support.timeout,
        "\(kind): 作業中のターンが割り込みに応える")
      XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), [slow, "/compact", "次のターン"], "\(kind)")

      try Support.sendNow(slow, in: hub)
      try Support.sendNow("/compact", in: hub)
      XCTAssertTrue(FileManager.default.createFile(atPath: gate, contents: nil))
      Support.waitForOutcomes(in: hub, atLeast: 2)

      XCTAssertEqual(
        conversationLog(hub),
        [
          "利用者: \(request)", "作業中", "利用者: \(first)", "返事", "利用者: \(slow)", "利用者: /compact",
          "終わり", "完了", "利用者: 次のターン", "完了",
        ], "\(kind)")
    }
  }

  func testSentNowInputIsDeliveredExactlyOnceWhateverTheReply() throws {
    struct Case {
      var kind = HarnessAgentKind.claude
      var arguments = ["--steering"]
      let input: String
      var isTaken = false
    }
    let cases = [
      Case(input: "!steer outcome promptRequired"),
      Case(input: "!steer error"),
      Case(arguments: [], input: "割り込みに未対応"),
      Case(kind: .agy, arguments: [], input: "!steer error"),
      Case(input: "!steer outcome startedNewTurn", isTaken: true),
    ]
    for item in cases {
      let label = "\(item.kind) \(item.input)"
      let hub = try startHub(kind: item.kind, adapterArguments: item.arguments)
      defer { Support.shutdown(hub) }
      Support.startSteerableTurn("!permission gate", in: hub)
      let inquiry = try Support.waitForPermission(in: hub, title: "gate")
      hub.submitHuman("先の予約")
      try Support.queueAndSendNow(item.input, in: hub)

      try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
      Support.waitForOutcomes(in: hub, atLeast: 2)

      let rest = item.isTaken ? [[item.input], ["先の予約"]] : [[item.input, "先の予約"]]
      XCTAssertEqual(shownDeliveries(hub), [["!permission gate"]] + rest, label)
      XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.state, .idle, label)
    }
  }

  func testNextTurnWaitsForSentNowInputLeftUnansweredByFinishedTurn() throws {
    for interrupts in [false, true] {
      let hub = try startHub()
      defer { Support.shutdown(hub) }
      let gate = TestScratch.caseDir.appendingPathComponent("late-\(interrupts)").path
      let late = "!steer after \(gate)"
      Support.startSteerableTurn("!permission gate", in: hub)
      let inquiry = try Support.waitForPermission(in: hub, title: "gate")
      hub.submitHuman("先の予約")
      try Support.queueAndSendNow(late, in: hub)

      try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
      pumpMain(until: { !hub.acceptsSteering }, timeout: Support.timeout, "ターンの応答が届く")
      nextTurn()
      XCTAssertEqual(shownDeliveries(hub), [["!permission gate"]], "届いたか分からない間は配らない")
      XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), ["先の予約", late])

      if interrupts {
        XCTAssertEqual(hub.interrupt().map(\.shown), ["先の予約", late])
        pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "停止でターンが終わる")
        XCTAssertEqual(shownDeliveries(hub), [["!permission gate"]])
      } else {
        XCTAssertTrue(FileManager.default.createFile(atPath: gate, contents: nil))
        Support.waitForOutcomes(in: hub, atLeast: 2)
        XCTAssertEqual(shownDeliveries(hub), [["!permission gate"], [late, "先の予約"]])
      }
    }
  }

  func testInterruptEndsAgyTurnWhileSentNowInputIsUnanswered() throws {
    let hub = try startHub(kind: .agy, adapterArguments: [])
    defer { Support.shutdown(hub) }
    Support.startSteerableTurn("!hang", in: hub)
    try Support.queueAndSendNow("!steer hang", in: hub)

    XCTAssertEqual(hub.interrupt().map(\.shown), ["!steer hang"])
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "停止でターンが終わる")

    XCTAssertEqual(shownDeliveries(hub), [["!hang"]])
    XCTAssertEqual(interruptedOutcomes(hub), 1)
  }

  func testCodexCommandWaitsForItsOwnTurnWhileSkillJoinsRunningTurn() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    store.updateCLICommands(
      [.init(name: "$deploy", description: "")], kind: .codex, cwd: TestScratch.caseDir.path)
    let log = HarnessPromptLog()
    let hub = try startHub(
      kind: .codex, adapterArguments: ["--steering"] + log.launchArguments, store: store)
    defer { Support.shutdown(hub) }
    let skill = "/deploy\n!echo"
    Support.startSteerableTurn("!await-steer", in: hub)
    for text in ["先の予約", "/compact", skill] { hub.submitHuman(text) }

    try Support.sendNow("/compact", in: hub)
    try Support.sendNow(skill, in: hub)
    Support.waitForOutcomes(in: hub, atLeast: 3)

    XCTAssertEqual(shownDeliveries(hub), [["!await-steer"], [skill], ["/compact"], ["先の予約"]])
    XCTAssertEqual(log.texts, ["!await-steer", "/compact", "先の予約"])
    XCTAssertEqual(Support.messages(in: hub, sessionId: "s1"), "$deploy\n!echo")
  }

  func testInputSentIntoInterruptedTurnIsRepeatedToCLIInNextTurn() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let steered = "割り込んだ文"

    for restarts in [false, true] {
      let log = HarnessPromptLog()
      let id = UUID().uuidString
      let launcher = Support.fakeLauncher(defaultArgs: ["--steering"] + log.launchArguments)
      var hub = try Support.awaitMain {
        try await registry.openNew(Support.makeOptions(conversationId: id, launcher: launcher))
      }
      Support.startSteerableTurn("!await-steer\n!hang", in: hub)
      try Support.queueAndSendNow(steered, in: hub)
      pumpMain(
        until: { self.shownDeliveries(hub).count == 2 }, timeout: Support.timeout, "割り込みの受理")

      if restarts {
        Support.awaitMainVoid { await registry.shutdown(conversationId: id) }
        hub = try Support.awaitMain {
          try await registry.openResumed(
            conversationId: id, options: Support.makeResumeOptions(launcher: launcher))
        }
      } else {
        hub.interrupt()
        pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "停止")
      }
      for text in ["続き", "その次"] {
        let next = Support.outcomeCount(in: hub) + 1
        hub.submitHuman(text)
        Support.waitForOutcomes(in: hub, atLeast: next)
      }

      let prompts = Array(log.texts.suffix(2))
      XCTAssertEqual(prompts.map { $0.contains(steered) }, [true, false], "再起動: \(restarts)")
      XCTAssertEqual(
        shownDeliveries(hub).suffix(2).joined().filter { $0.contains(steered) }, [],
        "会話に表示する中断通知には、割り込んだ発言を重ねて出さない")
    }
  }
}
