import Foundation
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessRewindTests {
  func testChildrenReturnToTheSamePointAsTheConversation() throws {
    var hub = try open(.claude)
    send(try startChild("りんご\n!say 一度目の報告"), in: hub)
    awaitRest(of: hub)
    send("続き\n" + (try resumeChild("s2", "みかん\n!say 二度目の報告")), in: hub)
    awaitRest(of: hub)
    send(try startChild("ぶどう\n!say 別の子の報告"), in: hub)
    awaitRest(of: hub)
    XCTAssertEqual(hub.sessions.map(\.id), ["s1", "s2", "s3"], "前提: 子が 2 つある")
    hub = try reopen(hub)

    try rewind(hub, to: "続き", sending: "!recall")

    assertMemory(of: hub, has: [], lacks: ["二度目の報告", "別の子の報告"])
    let reopened = try reopen(hub)
    XCTAssertEqual(reopened.sessions.map(\.id), ["s1", "s2"])
    XCTAssertFalse(Support.messages(in: reopened, sessionId: "s2").contains("二度目の報告"))
    send(try resumeChild("s2", "!recall"), in: reopened)
    awaitRest(of: reopened)
    assertMemory(of: reopened, "s2", has: ["りんご"], lacks: ["みかん"])
  }

  func testWhatTheAgentHasNotSeenYetIsDeliveredOnceUntilItsOriginIsRewound() throws {
    struct Case {
      let name: String
      var kind = HarnessAgentKind.claude
      let expected: String
      let prepare: (HarnessHub) throws -> HarnessHub
    }
    let report = "permission: allow"
    let answer = "選んだ答え"
    let cases = [
      Case(
        name: "後のターンで届いた、子の報告", expected: report, prepare: receivingReportInLaterTurn),
      Case(
        name: "届く前に親の応答を中断した、子の報告", expected: report,
        prepare: interruptedBeforeReceivingReport),
      Case(
        name: "続きを頼んだ後に中断した子の、保留していた報告", expected: report,
        prepare: interruptedAfterAskingToContinue),
      Case(
        name: "続きの報告を配り直した後の、続きを頼む前の報告", kind: .codex, expected: report,
        prepare: receivingReportAgainAfterContinuing),
      Case(name: "発話と同時に届いた、質問への回答", expected: answer, prepare: receivingAnswer),
      Case(
        name: "コマンドの後まで届いていない、質問への回答", expected: answer,
        prepare: sendingCommandBeforeReceivingAnswer),
      Case(
        name: "報告せずに中断した子を待つ会話", expected: "ORBE_DELIVERY kind=\"notice\"",
        prepare: interruptedWhileWaitingForReport),
    ]
    for testCase in cases {
      let hub = try testCase.prepare(open(testCase.kind))

      try rewind(hub, to: "みかん", sending: "!recall")
      assertMemory(of: hub, has: [], lacks: ["みかん"], testCase.name)
      XCTAssertEqual(countInMemory(of: hub, testCase.expected), 1, testCase.name)

      try rewind(hub, to: "りんご", sending: "!recall")
      assertMemory(of: hub, has: [], lacks: [testCase.expected], testCase.name)
    }
  }

  func countInMemory(of hub: HarnessHub, _ word: String) -> Int? {
    lastMemory(of: hub).map { $0.components(separatedBy: word).count - 1 }
  }

  private func receivingReportInLaterTurn(_ hub: HarnessHub) throws -> HarnessHub {
    send("りんご\n" + (try startChild("!permission 子の作業")), in: hub)
    say("みかん", in: hub)
    try allow("子の作業", in: hub)
    awaitRest(of: hub)
    return try reopen(hub)
  }

  private func interruptedBeforeReceivingReport(_ hub: HarnessHub) throws -> HarnessHub {
    send("りんご\n" + (try startChild("!permission 子の作業")), in: hub)
    hub.submitHuman("みかん\n!hang")
    pumpMain(until: { hub.rootSession.turn != nil }, "みかん への応答の開始")
    try allow("子の作業", in: hub)
    awaitEndOfChild(in: hub)
    hub.interrupt()
    awaitRest(of: hub)
    return hub
  }

  private func interruptedAfterAskingToContinue(_ hub: HarnessHub) throws -> HarnessHub {
    send("りんご\n" + (try startChild("!permission 一度目の作業")), in: hub)
    _ = try Support.waitForPermission(in: hub, title: "一度目の作業")
    send("みかん\n" + (try resumeChild("s2", "!permission 二度目の作業")), in: hub)
    try allow("一度目の作業", in: hub)
    _ = try Support.waitForPermission(in: hub, title: "二度目の作業")
    hub.interrupt()
    awaitRest(of: hub)
    return hub
  }

  private func receivingReportAgainAfterContinuing(_ hub: HarnessHub) throws -> HarnessHub {
    send("りんご\n" + (try startChild("!permission 一度目の作業")), in: hub)
    let resuming = try resumeChild("s2", "!permission 二度目の作業\n!say みかん の報告")
    hub.submitHuman("みかん\n!permission 親の作業\n" + resuming)
    _ = try Support.waitForPermission(in: hub, title: "親の作業")
    try allow("一度目の作業", in: hub)
    awaitEndOfChild(in: hub)
    try allow("親の作業", in: hub)
    _ = try Support.waitForPermission(in: hub, title: "二度目の作業")
    pumpMain(
      until: {
        Support.deliveredItems(in: hub, sessionId: "s1").joined().contains { $0.kind == .childDone }
          && hub.rootSession.turn == nil
      }, timeout: Support.timeout, "一度目の作業の報告の受取")
    say("もも", in: hub)
    hub.submitHuman("待機\n!hang")
    pumpMain(until: { hub.rootSession.turn != nil }, "待機 への応答の開始")
    try allow("二度目の作業", in: hub)
    awaitEndOfChild(in: hub)
    hub.interrupt()
    awaitRest(of: hub)
    hub.submitHuman("途中\n!hang")
    pumpMain(until: { hub.rootSession.turn != nil }, "途中 への応答の開始")
    hub.interrupt()
    awaitRest(of: hub)
    say("ぶどう", in: hub)
    try rewind(hub, to: "ぶどう", sending: "!recall")
    assertMemory(of: hub, has: ["みかん の報告"], lacks: [], "前提: 続きの報告を配り直した")
    return hub
  }

  private func awaitEndOfChild(in hub: HarnessHub) {
    pumpMain(
      until: { hub.sessionSnapshot(id: "s2")?.isConnected == false }, timeout: Support.timeout,
      "子の完了")
  }

  private func receivingAnswer(_ hub: HarnessHub) throws -> HarnessHub {
    hub.submitHuman("りんご\n" + (try askingUser()) + "\n!permission 親の作業")
    _ = try Support.waitForPermission(in: hub, title: "親の作業")
    try answerQuestion(in: hub)
    hub.submitHuman("みかん\n!say はい")
    try allow("親の作業", in: hub)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    awaitRest(of: hub)
    return hub
  }

  private func sendingCommandBeforeReceivingAnswer(_ hub: HarnessHub) throws -> HarnessHub {
    hub.submitHuman("りんご\n" + (try askingUser()) + "\n!hang")
    pumpMain(until: { !hub.inquiries.isEmpty }, "質問の受付")
    try answerQuestion(in: hub)
    hub.interrupt()
    awaitRest(of: hub)
    send("/context みかん", in: hub)
    return hub
  }

  private func interruptedWhileWaitingForReport(_ hub: HarnessHub) throws -> HarnessHub {
    send("りんご\n" + (try startChild("!permission 子の作業")), in: hub)
    _ = try Support.waitForPermission(in: hub, title: "子の作業")
    say("みかん", in: hub)
    hub.interrupt()
    awaitRest(of: hub)
    return hub
  }

  func testWhatAStoppedTurnReceivedIsDeliveredOnceHoweverOftenRewound() throws {
    for switchesCLI in [false, true] {
      var hub = try open(switchesCLI ? .claude : .codex)
      let name = "CLI の切替の直後: \(switchesCLI)"
      send(try startChild("!permission 子の作業"), in: hub)
      hub.submitHuman(try askingUser() + "\n!hang")
      pumpMain(until: { hub.inquiries.contains { !$0.isPermission } }, "質問の受付")
      try answerQuestion(in: hub)
      try allow("子の作業", in: hub)
      awaitEndOfChild(in: hub)
      hub.interrupt()
      awaitRest(of: hub)
      if switchesCLI {
        XCTAssertEqual(
          try Support.awaitMain { await hub.handoffRoot(to: .codex) },
          .switched(kind: .codex, model: "fake-small"))
      }
      hub.submitHuman("みかん\n!hang")
      pumpMain(until: { hub.rootSession.turn != nil }, "みかん への応答の開始")
      XCTAssertEqual(
        Support.deliveredItems(in: hub, sessionId: "s1").last?.map(\.kind)
          .filter { !$0.isUserInput && $0 != .notice },
        [.userAnswer, .childDone], "前提: 出力の前に止まるターンで届く")
      hub.interrupt()
      awaitRest(of: hub)
      say("ぶどう", in: hub)

      var target = "ぶどう"
      for word in ["一度目", "二度目", "開き直した後"] {
        if word == "開き直した後" { hub = try reopen(hub) }
        try rewind(hub, to: target, sending: "!recall \(word)")

        for kind in ["childDone", "userAnswer"] {
          XCTAssertEqual(
            countInMemory(of: hub, "ORBE_DELIVERY kind=\"\(kind)\""), 1, "\(name) \(word) \(kind)")
        }
        XCTAssertEqual(undeliveredRecords(in: hub), 1, "\(name) \(word)")
        target = word
      }
    }
  }

  private func undeliveredRecords(in hub: HarnessHub) -> Int {
    hub.entries(forSession: "s1").count { if case .undelivered = $0 { true } else { false } }
  }

  func testAnAnswerTheAgentMightNotRememberCannotBeRewoundTo() throws {
    let restorable: [HarnessAgentKind: [String: Bool]] = [
      .codex: ["りんご": true, "失敗": true, "みかん": false, "中断": true, "ぶどう": true],
      .agy: ["りんご": true, "失敗": true, "みかん": true, "中断": true, "ぶどう": true],
    ]
    for (kind, expected) in restorable {
      let hub = try open(kind)
      say("りんご", in: hub)
      send("失敗\n!say 途中\n!prompt-error", in: hub)
      say("みかん", in: hub)
      hub.submitHuman("中断\n!hang")
      pumpMain(until: { hub.rootSession.turn != nil }, "中断 への応答の開始")
      hub.interrupt()
      awaitRest(of: hub)
      say("ぶどう", in: hub)

      for (word, isRestorable) in expected {
        let index = try XCTUnwrap(rewindPoint(word, in: hub)).entryIndex
        XCTAssertEqual(
          HarnessRewindSelection.at(entryIndex: index, in: hub.sessionHistories)?.isRestorable,
          isRestorable, "\(kind) \(word)")
      }
      try rewind(hub, to: "ぶどう", sending: "!recall")
      assertMemory(of: hub, has: ["りんご", "みかん"], lacks: ["ぶどう"], "\(kind)")
    }
  }

  func testARewindThatCouldNotBeSavedIsSavedLater() throws {
    for closesWhileFull in [false, true] {
      let hub = try open(.claude)
      let id = hub.conversationId
      say("りんご", in: hub)
      send("みかん\n" + (try startChild("!say 子の報告")), in: hub)
      awaitRest(of: hub)

      try withFullDisk(in: harnessConversationsFolder()) {
        try rewind(hub, to: "みかん", sending: "すもも")
        XCTAssertEqual(
          try store.database?.loadConversation(id: id)?.sessions.map(\.id), ["s1", "s2"],
          "前提: 書けていない")
        if closesWhileFull {
          try Support.awaitMain { [registry] in await registry!.shutdown(conversationId: id) }
        }
      }
      if closesWhileFull { store.close() } else { say("ぶどう", in: hub) }

      let reader = closesWhileFull ? HarnessConversationStore.open(holding: [id]) : store!
      defer { if closesWhileFull { reader.close() } }
      let saved = try XCTUnwrap(reader.database?.loadConversation(id: id))
      XCTAssertEqual(saved.sessions.map(\.id), ["s1"])
      XCTAssertEqual(
        HarnessRewindPoint.all(in: saved.sessions[0].entries).map { $0.text.prefix(3) },
        closesWhileFull ? ["りんご", "すもも"] : ["りんご", "すもも", "ぶどう"])
    }
  }

  func testTheLastExchangeAndSentMessagesComeFromTheConversationThatRemains() throws {
    let hub = try open(.claude)
    let id = try XCTUnwrap(UUID(uuidString: hub.conversationId))
    send([try askingUser(), try startChild("!permission 子の作業")].joined(separator: "\n"), in: hub)
    send("りんご\n!say 残す応答", in: hub)
    say("みかん", in: hub)
    let outcomes = Support.outcomeCount(in: hub)
    try allow("子の作業", in: hub)
    Support.waitForOutcomes(in: hub, atLeast: outcomes + 1)
    hub.interrupt()
    awaitRest(of: hub)
    let kept = try XCTUnwrap(rewindPoint("みかん", in: hub)).entryIndex

    let sent = "ぶどう\n!permission 親の作業"
    try Support.awaitMain { try await hub.rewind(to: kept, sending: sent) }
    _ = try Support.waitForPermission(in: hub, title: "親の作業")
    XCTAssertEqual(
      hub.entries(forSession: "s1")[(kept - 1)...].prefix(3).map(\.entryType),
      ["context-position", "undelivered", "cancelled"], "前提: 巻き戻しに伴う記録がある")
    var exchange = try store.lastExchange(of: id)
    XCTAssertEqual([exchange.prompt, exchange.response], [Passage(sent), Passage("残す応答")])
    XCTAssertEqual(exchange.relation, .earlier)

    try allow("親の作業", in: hub)
    awaitRest(of: hub)
    exchange = try store.lastExchange(of: id)
    XCTAssertEqual(
      [exchange.prompt, exchange.response], [Passage(sent), Passage("permission: allow")])
    XCTAssertEqual(exchange.relation, .answer)
    let messages = try XCTUnwrap(store.sentMessages(in: hub.conversationId))
    XCTAssertEqual(
      messages.all.dropFirst().map(\.text), ["りんご !say 残す応答", "ぶどう !permission 親の作業"])
  }

  private func askingUser() throws -> String {
    try Support.toolLine(
      "AskUserQuestion",
      ["questions": [["question": "q", "header": "h", "options": [], "multiSelect": false]]])
  }

  private func answerQuestion(in hub: HarnessHub) throws {
    let asked = try XCTUnwrap(hub.inquiries.first { !$0.isPermission })
    try hub.answer(inquiryId: asked.id, with: .question(answers: ["選んだ答え"]))
  }

  func allow(_ title: String, in hub: HarnessHub) throws {
    let inquiry = try Support.waitForPermission(in: hub, title: title)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
  }
}
