import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport
  private typealias Probe = HarnessAutoFallbackProbe

  func testNextTurnModelSwitchesCLIBeforeTheQueuedInputWhileAChildKeepsRunning() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    let dump = TestScratch.caseDir.appendingPathComponent("codex-session.json").path
    let launcher = Support.fakeLauncher(argsByKind: [.codex: ["--dump-session", dump]])
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, launcher: launcher, contextProvider: provider))
    }
    defer { Support.shutdown(hub) }
    hub.submitHuman(
      [
        try startWorker("!permission gate-child\n!say 子の結果"),
        try startWorker(try Support.toolLine("AskParent", ["question": "どちらにしますか"])),
      ].joined(separator: "\n"))
    let childGate = try Support.waitForPermission(in: hub, title: "gate-child", sessionId: "s2")
    Support.waitForOutcomes(in: hub, atLeast: 2)

    let finishTurn = try startHeldTurn(in: hub)
    XCTAssertEqual(
      try Support.awaitMain {
        await hub.handoffRoot(to: .codex, model: .explicit("fake-large"), origin: .manual)
      },
      .appliesNextTurn)
    hub.submitHuman("!say 次のターン")
    XCTAssertEqual(hub.rootSession.kind, .claude)
    try finishTurn()
    Support.waitForOutcomes(in: hub, atLeast: 4)

    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertEqual(hub.rootSession.currentModel, "fake-large")
    XCTAssertNil(hub.nextTurnModel)
    let turnKinds = Probe.outcomes(hub).map { outcome -> HarnessAgentKind? in
      guard case .completed(_, _, _, let meta) = outcome else { return nil }
      return meta?.kind
    }
    XCTAssertEqual(
      turnKinds, [.claude, .claude, .claude, .codex], "進行中だったターンは元の CLI で終わる")
    let entries = hub.entries(forSession: "s1")
    let boundary = try XCTUnwrap(
      entries.firstIndex {
        if case .parentHandoff = $0 { return true }
        return false
      })
    guard case .outcome = entries[boundary - 1],
      case .parentHandoff(let handoff) = entries[boundary],
      case .delivered(let items, _) = entries[boundary + 1]
    else { return XCTFail("ターンの終了・切替・発言の順に並ぶ: \(entries)") }
    XCTAssertEqual(items.map(\.shown), ["!say 次のターン"])
    let context = try XCTUnwrap(
      HarnessParentHandoffTestSupport.systemPromptText(HarnessTestSupport.readJSON(atPath: dump)))
    XCTAssertTrue(context.contains("## 稼働中の子セッション"))
    XCTAssertEqual(
      handoff.resumableChildren.map(\.id), ["s3"], "親の回答を待つ子だけを、指示で再開できる子として伝える")

    try hub.answer(inquiryId: childGate.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: 5)
    XCTAssertTrue(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.contains {
        $0.kind == .childDone && $0.shown.contains("子の結果")
      }, "切替前に始めた子の報告は、新しい CLI の親に届く")
  }

  func testFailedNextTurnSwitchReturnsTheInputAndRetriesOnTheNextSubmission() throws {
    var isBroken = true
    let base = Support.fakeLauncher()
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .claude,
          launcher: { kind in
            if kind == .codex, isBroken {
              throw HarnessHubError.invalidConversationId("launcher")
            }
            return try await base(kind)
          }))
    }
    defer { Support.shutdown(hub) }
    var returned: [String] = []
    _ = hub.addObserver { event in
      if case .recoveredInput(let items) = event { returned += items.map(\.shown) }
    }

    let finishTurn = try startHeldTurn(in: hub)
    _ = try Support.awaitMain {
      await hub.handoffRoot(to: .codex, model: .explicit("fake-large"), origin: .manual)
    }
    hub.submitHuman("!say 次のターン")
    try finishTurn()
    pumpMain(
      until: { hub.nextTurnModel?.phase == .failed(.init(changesCLI: true, returnsInput: true)) },
      timeout: Support.timeout, "切替の失敗")

    XCTAssertEqual(returned, ["!say 次のターン"])
    XCTAssertEqual(hub.rootSession.kind, .claude)
    XCTAssertEqual(Support.outcomeCount(in: hub), 1, "元のモデルでターンを始めない")
    guard case .model(let failure) = hub.entries(forSession: "s1").last else {
      return XCTFail("失敗の行が残る")
    }
    XCTAssertEqual(failure.result, .failed)
    XCTAssertEqual(failure.requested, "fake-large")
    XCTAssertEqual(
      JobConversationProgress(of: hub, since: 0), .interrupted, "1 つ前のターンの完了を成功と判定しない")

    isBroken = false
    hub.submitHuman("!say 次のターン")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertNil(hub.nextTurnModel)
  }

  func testFailedNextTurnSwitchKeepsTheReportAndAcceptsAnotherSelectionWhileWorkRemains() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    let launcher = Support.fakeLauncher(argsByKind: [.claude: ["--reject-model", "fake-large"]])
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, launcher: launcher, contextProvider: provider))
    }
    defer { Support.shutdown(hub) }
    let question: [String: Any] = [
      "question": "続けますか", "header": "確認", "multiSelect": false,
      "options": [["label": "はい", "description": "続行"]],
    ]
    hub.submitHuman(
      [
        try startWorker("!permission gate-report\n!say 子の結果"),
        try startWorker("!permission gate-running"),
        try Support.toolLine("AskUserQuestion", ["questions": [question]]),
      ].joined(separator: "\n"))
    let reporting = try Support.waitForPermission(in: hub, title: "gate-report")
    _ = try Support.waitForPermission(in: hub, title: "gate-running")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let finishTurn = try startHeldTurn(in: hub)
    _ = try Support.awaitMain { await hub.setModel("fake-large", origin: .manual) }
    try finishTurn()
    Support.waitForOutcomes(in: hub, atLeast: 2)

    try hub.answer(inquiryId: reporting.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: { hub.nextTurnModel?.phase == .failed(.init(changesCLI: false, returnsInput: false)) },
      timeout: Support.timeout, "報告で始まるターンの直前に行う切替の失敗")
    XCTAssertEqual(Support.outcomeCount(in: hub), 2, "元のモデルでターンを始めない")

    XCTAssertEqual(
      try Support.awaitMain { await hub.handoffRoot(to: .codex) }, .appliesNextTurn,
      "子の稼働中や、未回答の質問が残っているときも選び直せる")
    hub.submitHuman("!say 続き")
    Support.waitForOutcomes(in: hub, atLeast: 3)
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertEqual(
      Support.deliveredItems(in: hub, sessionId: "s1").last?.map(\.kind), [.childDone, .human],
      "送らなかった報告は、次のターンで一緒に届く")

    let pending = try XCTUnwrap(hub.inquiries.first { $0.questionNumber != nil })
    try hub.answer(inquiryId: pending.id, with: .question(answers: ["はい"]))
    Support.waitForOutcomes(in: hub, atLeast: 4)
    XCTAssertEqual(
      Support.deliveredItems(in: hub, sessionId: "s1").last?.map(\.kind), [.userAnswer],
      "切替前の質問への回答は、新しい CLI の親に届く")
  }

  func testTheNewCLIIsToldTheContentOfQuestionsWhoseAnswersHaveNotArrived() throws {
    for (isAnswered, label) in [(false, "未回答"), (true, "回答済み")] {
      let dump = TestScratch.caseDir.appendingPathComponent("codex-\(isAnswered).json").path
      let launcher = Support.fakeLauncher(argsByKind: [.codex: ["--dump-session", dump]])
      let hub = try Support.awaitMain {
        try await HarnessHub.start(Support.makeOptions(kind: .claude, launcher: launcher))
      }
      defer { Support.shutdown(hub) }
      let question: [String: Any] = [
        "question": "どちらで進めますか", "header": "方式", "multiSelect": false,
        "options": [
          ["label": "案 A", "description": "既存を拡張する"],
          ["label": "案 B", "description": "新しく作る"],
        ],
      ]
      hub.submitHuman(try Support.toolLine("AskUserQuestion", ["questions": [question]]))
      Support.waitForOutcomes(in: hub, atLeast: 1)
      let finishTurn = try startHeldTurn(in: hub, gate: "finish-\(isAnswered)")
      _ = try Support.awaitMain { await hub.handoffRoot(to: .codex) }
      let pending = try XCTUnwrap(hub.inquiries.first)
      let number = try XCTUnwrap(pending.questionNumber)
      if isAnswered {
        try hub.answer(inquiryId: pending.id, with: .question(answers: ["案 B"]))
      }
      hub.submitHuman("!say 次のターン")
      try finishTurn()
      Support.waitForOutcomes(in: hub, atLeast: 3)

      let context = try XCTUnwrap(
        HarnessParentHandoffTestSupport.systemPromptText(
          HarnessTestSupport.readJSON(atPath: dump)))
      XCTAssertTrue(
        context.contains(
          """
          - 質問 \(number)（\(label)）
            方式: どちらで進めますか
            - 案 A: 既存を拡張する
            - 案 B: 新しく作る
          """), context)
    }
  }

  func testInterruptingTheNextTurnSwitchKeepsTheSelection() throws {
    let launcher = Support.fakeLauncher(argsByKind: [.codex: ["--no-connect"]])
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, launcher: launcher))
    }
    defer { Support.shutdown(hub) }
    let finishTurn = try startHeldTurn(in: hub)
    _ = try Support.awaitMain { await hub.handoffRoot(to: .codex) }
    hub.submitHuman("!say 次のターン")
    try finishTurn()
    pumpMain(
      until: { hub.nextTurnModel?.phase == .applying }, timeout: Support.timeout, "反映の開始")
    XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), ["!say 次のターン"], "発言は予約のまま待つ")
    XCTAssertTrue(hub.hasRunningTurn, "切替中も停止できる")

    XCTAssertEqual(hub.interrupt().map(\.shown), ["!say 次のターン"])
    pumpMain(
      until: { hub.nextTurnModel?.phase == .waiting && hub.rootSession.pumpTask == nil },
      timeout: Support.timeout, "中断後の待機")
    XCTAssertEqual(hub.rootSession.kind, .claude)
    XCTAssertFalse(
      hub.entries(forSession: "s1").contains {
        if case .model = $0 { return true }
        return false
      }, "利用者が止めた切替を失敗として残さない")
  }

  func testNextTurnModelAndItsEffortSurviveReopeningTheConversation() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let launcher = Support.fakeLauncher(
      defaultArgs: ["--efforts-json", HarnessEffortTestCase.bothModels])
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(launcher: launcher, store: store))
    }
    let finishTurn = try startHeldTurn(in: hub)
    _ = try Support.awaitMain { await hub.setModel("fake-large", origin: .manual) }
    _ = try Support.awaitMain { await hub.setEffort("high") }
    let selected = try XCTUnwrap(hub.nextTurnModel)
    XCTAssertEqual(selected.effort, "high")
    try finishTurn()
    Support.waitForOutcomes(in: hub, atLeast: 1)
    Support.shutdown(hub)

    let reopened = try Support.awaitMain {
      try await HarnessHub.resume(
        saved: store.loadConversation(id: hub.conversationId),
        options: Support.makeResumeOptions(launcher: launcher, store: store))
    }
    defer { Support.shutdown(reopened) }
    XCTAssertEqual(reopened.nextTurnModel, selected)
    XCTAssertEqual(reopened.rootSession.currentModel, "fake-small")
    reopened.submitHuman("!say 続き")
    Support.waitForOutcomes(in: reopened, atLeast: 2)
    XCTAssertEqual(reopened.rootSession.currentModel, "fake-large")
    XCTAssertEqual(reopened.sessionSnapshot(id: "s1")?.effort, "high")
    XCTAssertNil(try store.loadConversation(id: hub.conversationId).nextTurnModel)
  }

  private func startWorker(_ prompt: String) throws -> String {
    try Support.toolLine("Agent", ["agent": "worker", "prompt": prompt])
  }

  private func startHeldTurn(
    in hub: HarnessHub, gate name: String = "finish-turn"
  ) throws -> () throws -> Void {
    let gate = TestScratch.caseDir.appendingPathComponent(name)
    hub.submitHuman("!say 進行中\n!await-file \(gate.path)")
    pumpMain(
      until: { hub.pendingEntries(forSession: "s1").contains(.message(text: "進行中")) },
      timeout: Support.timeout, "ターンの開始")
    return { try Data().write(to: gate) }
  }
}
