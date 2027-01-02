import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport
  private typealias Probe = HarnessAutoFallbackProbe

  func testSendNowHandsTheTurnToTheSelectedModelHoweverTheOldModelEndsIt() throws {
    let (sent, kept) = ("!say 返事", "!say 残り")
    let errors = ["-32000", "-32003"].map { "!prompt-error-on claude/fake-small \($0) {}" }
    let cases =
      (["", "!stop cancelled"] + errors).map { (HarnessAgentKind.claude, $0) }
      + ([""] + errors).map { (.codex, $0) }
    for (index, (target, ending)) in cases.enumerated() {
      let label = "\(target) \(ending)"
      let log = HarnessPromptLog()
      let dump = TestScratch.caseDir.appendingPathComponent("session-\(index).json").path
      let hub = try startHub(
        launcher: Support.fakeLauncher(
          defaultArgs: ["--steering", "--dump-session", dump] + log.launchArguments))
      defer { Support.shutdown(hub) }
      let sentBefore = log.texts.count
      let gate = gatePath("finish-\(index)")
      let request =
        "!say 前半\n!ran 手順 1\n!running step 手順 2\n!await-file \(gate)\n!finish step failed\n\(ending)"
      Support.startSteerableTurn(request, in: hub)
      pumpMain(
        until: { self.rows(hub).contains("手順 1 completed") }, timeout: Support.timeout,
        "\(label): 作業の途中")
      try select(target, in: hub)
      for text in [kept, sent] { hub.submitHuman(text) }
      try Support.sendNow(sent, in: hub)

      XCTAssertEqual(hub.nextTurnModel?.phase, .applying, label)
      XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), [kept, sent], "\(label): 切り替わるまで予約に残る")
      XCTAssertFalse(hub.acceptsSteering, label)
      XCTAssertNotNil(hub.modelSwitchBlocker, label)
      XCTAssertNotNil(hub.effortChangeBlocker, label)
      try open(gate)
      Support.waitForOutcomes(in: hub, atLeast: 2)

      let switched = target == .codex ? "引き継ぎ codex" : "モデル switched fake-large"
      let worked = ["利用者: \(request)", "前半", "手順 1 completed", "手順 2 unknown"]
      let completed = "完了 \(target.rawValue) fake-large"
      XCTAssertEqual(
        Array(rows(hub).prefix(6)), worked + [switched, "利用者: \(sent)"], label)
      XCTAssertEqual(
        rows(hub).suffix(5), ["返事", completed, "利用者: \(kept)", "残り", completed], label)

      let prompts = log.texts.dropFirst(sentBefore)
      XCTAssertEqual(prompts.count, 3, label)
      let continuation = try XCTUnwrap(prompts.dropFirst().first)
      guard target == .codex else {
        XCTAssertEqual(
          continuation,
          "利用者の選択により、モデルを切り替えました。実行中だったツール呼び出しは途中で止まっています。途中で届いた発言に答えながら、中断した作業の残りを続けてください。"
            + "作業の途中で届いた発言は次のとおりです。\n\n\(sent)", label)
        continue
      }
      XCTAssertTrue(continuation.hasPrefix("利用者の選択により、別の CLI へ引き継ぎました。"), label)
      for text in [request, sent] {
        XCTAssertEqual(continuation.components(separatedBy: text).count, 2, "\(label): \(text)")
      }
      let context = try XCTUnwrap(
        HarnessParentHandoffTestSupport.systemPromptText(HarnessTestSupport.readJSON(atPath: dump)))
      XCTAssertTrue(
        context.contains("応答:\n前半\n\n実行済みのステップ:\n- Bash 手順 1\n- Bash 手順 2（途中で停止）"), context)
    }
  }

  func testAToolStoppedByTheHandoffIsNotReportedAsItsOwnFailure() throws {
    let request = """
      !say ⚠ Quota exceeded.
      !running a 先に失敗
      !finish a failed
      !running b 途中
      !running c 入れ違いに完了
      !await-cancel
      !finish b failed
      !finish c completed
      """
    for handsOff in [true, false] {
      let dump = TestScratch.caseDir.appendingPathComponent("session-\(handsOff).json").path
      let hub = try startHub(
        kind: .agy, launcher: Support.fakeLauncher(defaultArgs: ["--dump-session", dump]))
      defer { Support.shutdown(hub) }
      hub.agyQuotaVerifier = { _, _ in
        XCTFail("利用枠の確認を待たずに切り替える")
        return .inconclusive
      }
      Support.startSteerableTurn(request, in: hub)
      pumpMain(
        until: { hub.pendingEntries(forSession: "s1").count == 2 }, timeout: Support.timeout,
        "ツールの実行中")
      try select(.codex, in: hub)
      if handsOff { try Support.queueAndSendNow("!say 返事", in: hub) } else { hub.interrupt() }
      pumpMain(
        until: {
          handsOff
            ? self.rows(hub).last == "利用者: !say 返事" : Support.outcomeCount(in: hub) == 1
        }, timeout: Support.timeout, "打ち切りの後")

      XCTAssertEqual(
        rows(hub).dropFirst(2).prefix(3),
        ["先に失敗 failed", handsOff ? "途中 unknown" : "途中 failed", "入れ違いに完了 completed"])
      guard handsOff else { continue }
      let context = try XCTUnwrap(
        HarnessParentHandoffTestSupport.systemPromptText(HarnessTestSupport.readJSON(atPath: dump)))
      XCTAssertTrue(
        context.contains(
          "実行済みのステップ:\n- Bash 先に失敗（失敗）\n- Bash 入れ違いに完了\n- Bash 途中（途中で停止）"), context)
    }
  }

  func testSentInputsThenTheAnswerToAnOpenQuestionReachTheSelectedModelInOrder() throws {
    let question = try Support.questionLine()
    let second = "!say 後に送る"
    for (work, first, inquiries) in [
      ("!permission gate", "!say 先に送る", 2), ("!hang", "!steer hang\n!say 先に送る", 1),
    ] {
      let hub = try startHub()
      defer { Support.shutdown(hub) }
      Support.startSteerableTurn("\(question)\n\(work)", in: hub)
      pumpMain(
        until: { hub.inquiries.count == inquiries }, timeout: Support.timeout, "\(work): 作業の途中")
      for text in [second, first] { hub.submitHuman(text) }
      try Support.sendNow(first, in: hub)
      try select(.claude, in: hub)
      try Support.sendNow(second, in: hub)
      Support.waitForOutcomes(in: hub, atLeast: 1)

      let completed = "完了 claude fake-large"
      XCTAssertEqual(
        rows(hub).suffix(5),
        [
          "モデル switched fake-large", "利用者: \(first)", "利用者: \(second)", "先に送る後に送る",
          completed,
        ], work)
      XCTAssertEqual(
        hub.inquiries.map(\.isPermission), [false], "\(work): 元のモデルの作業に対する確認だけを取り下げる")

      let pending = try XCTUnwrap(hub.inquiries.first)
      try hub.answer(inquiryId: pending.id, with: .question(answers: ["はい"]))
      Support.waitForOutcomes(in: hub, atLeast: 2)
      XCTAssertEqual(
        Support.deliveredItems(in: hub, sessionId: "s1").last?.map(\.kind), [.userAnswer], work)
      XCTAssertEqual(rows(hub).last, completed, work)
    }
  }

  func testACLICommandSentNowRunsAloneOnTheSelectedModelAfterTheTurn() throws {
    let hub = try startHub()
    defer { Support.shutdown(hub) }
    let gate = gatePath("finish")
    let request = "!await-file \(gate)\n!say 作業の終わり"
    Support.startSteerableTurn(request, in: hub)
    try select(.claude, in: hub)
    for text in ["!say 残り", "/compact"] { hub.submitHuman(text) }
    try Support.sendNow("/compact", in: hub)
    XCTAssertEqual(hub.nextTurnModel?.phase, .waiting, "作業を打ち切らない")
    try open(gate)
    Support.waitForOutcomes(in: hub, atLeast: 3)

    XCTAssertEqual(
      rows(hub),
      [
        "利用者: \(request)", "作業の終わり", "完了 claude fake-small", "モデル switched fake-large",
        "利用者: /compact", "完了 claude fake-large", "利用者: !say 残り", "残り", "完了 claude fake-large",
      ])
  }

  func testACommandJoinsTheHandoffOnlyWhenTheSelectedCLIReadsItInsideAPrompt() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    for (kind, name) in [(HarnessAgentKind.claude, "deploy"), (.codex, "$deploy")] {
      store.updateCLICommands(
        [.init(name: name, description: "")], kind: kind, cwd: TestScratch.caseDir.path)
    }
    let command = "/deploy\n!say 配置"
    for (current, selected, joins) in [
      (HarnessAgentKind.claude, HarnessAgentKind.codex, true), (.codex, .claude, false),
    ] {
      let log = HarnessPromptLog()
      let hub = try startHub(
        kind: current,
        launcher: Support.fakeLauncher(defaultArgs: ["--steering"] + log.launchArguments),
        store: store)
      defer { Support.shutdown(hub) }
      let gate = gatePath("finish-\(current)")
      Support.startSteerableTurn("!say 前半\n!await-file \(gate)", in: hub)
      try select(selected, in: hub)
      try Support.queueAndSendNow(command, in: hub)
      XCTAssertEqual(hub.nextTurnModel?.phase, joins ? .applying : .waiting, "\(selected)")
      try open(gate)
      Support.waitForOutcomes(in: hub, atLeast: joins ? 1 : 2)

      let prompt = try XCTUnwrap(log.texts.last)
      if joins {
        XCTAssertTrue(prompt.contains("\n$deploy\n!say 配置\n"), prompt)
      } else {
        XCTAssertEqual(prompt, command, "コマンドは単独で送る")
      }
      XCTAssertEqual(rows(hub).last, "完了 \(selected.rawValue) fake-large")
    }
  }

  func testStoppingAHandoffReturnsTheInputAndKeepsTheSelection() throws {
    for stopsWhileConnecting in [false, true] {
      let hub = try startHub(
        launcher: Support.fakeLauncher(
          argsByKind: [.codex: ["--no-connect"]], defaultArgs: ["--steering"]))
      defer { Support.shutdown(hub) }
      let gate = gatePath("finish-\(stopsWhileConnecting)")
      Support.startSteerableTurn("!await-file \(gate)", in: hub)
      try select(.codex, in: hub)
      try Support.queueAndSendNow("!say 返事", in: hub)
      if stopsWhileConnecting {
        try open(gate)
        pumpMain(
          until: { hub.isParentHandoffInProgress }, timeout: Support.timeout, "選んだモデルへの接続")
      }

      XCTAssertEqual(hub.interrupt().map(\.shown), ["!say 返事"])
      if !stopsWhileConnecting { try open(gate) }
      Support.waitForOutcomes(in: hub, atLeast: 1)

      XCTAssertEqual(Probe.outcomes(hub), [.cancelled(cause: .interrupt)])
      XCTAssertEqual(hub.nextTurnModel?.phase, .waiting)
      XCTAssertEqual(hub.rootSession.kind, .claude)
      XCTAssertEqual(rows(hub).filter { $0.hasPrefix("モデル") }, [], "利用者が止めた切替を失敗として残さない")
    }
  }

  func testAFailedHandoffStopsTheWorkUntilTheNextInput() throws {
    for asksParent in [false, true] {
      var isBroken = true
      let log = HarnessPromptLog()
      let base = Support.fakeLauncher(defaultArgs: ["--steering"] + log.launchArguments)
      let provider = StubHarnessContextProvider()
      provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
      let hub = try startHub(contextProvider: provider) { kind in
        if kind == .codex, isBroken { throw HarnessHubError.invalidConversationId("launcher") }
        return try await base(kind)
      }
      defer { Support.shutdown(hub) }
      var returned: [String] = []
      _ = hub.addObserver { event in
        if case .recoveredInput(let items) = event { returned += items.map(\.shown) }
      }
      let gate = gatePath("finish-\(asksParent)")
      try startDelegatingTurn(asksParent: asksParent, until: gate, in: hub)
      let childGate = try Support.waitForPermission(in: hub, title: "gate-child", sessionId: "s2")
      try select(.codex, in: hub)
      hub.submitHuman("!say 残り")
      try Support.queueAndSendNow("!say 返事", in: hub)
      try open(gate)
      Support.waitForOutcomes(in: hub, atLeast: 1)

      XCTAssertEqual(returned, ["!say 残り", "!say 返事"])
      XCTAssertEqual(
        hub.nextTurnModel?.phase,
        .failed(.init(changesCLI: true, returnsInput: true, stopsTurn: true)))
      XCTAssertEqual(rows(hub).suffix(2).first, "モデル failed fake-large")
      XCTAssertEqual(
        Probe.outcomes(hub), [.cancelled(cause: .modelSwitchFailed, waits: [.child("s2")])])

      if asksParent { hub.dismissNextTurnFailure() } else { try select(.codex, in: hub) }
      try hub.answer(inquiryId: childGate.id, with: .permission(optionId: "allow"))
      let report: HarnessDeliveryKind = asksParent ? .childQuestion : .childDone
      pumpMain(
        until: {
          hub.rootSession.inbox.last?.delivery.kind == report
            && hub.sessionById["s2"]?.turn == nil
        }, timeout: Support.timeout, "\(report): 子からの知らせ")
      nextTurn()
      XCTAssertEqual(hub.nextTurnModel?.phase, .waiting, "\(report): 利用者の発言まで、切り替えも再開もしない")
      XCTAssertEqual(JobConversationProgress(of: hub, since: 0), .interrupted, "\(report)")
      XCTAssertFalse(
        hub.entries(forSession: "s1").contains(.deadlock(waitingChildren: ["s2"])), "\(report)")

      isBroken = false
      hub.submitHuman("!say 返事")
      Support.waitForOutcomes(in: hub, atLeast: 2)
      XCTAssertEqual(hub.rootSession.kind, .codex)
      XCTAssertEqual(
        Support.deliveredItems(in: hub, sessionId: "s1").last?.map(\.kind),
        [.notice, report, .human])
      let prompt = try XCTUnwrap(log.texts.last)
      XCTAssertTrue(prompt.contains("以下の依頼の残りを続けてください。\n\n[利用者] !tool Agent"), prompt)
      XCTAssertTrue(prompt.contains("!say 前半"), prompt)
    }
  }

  private func startDelegatingTurn(
    asksParent: Bool, until gate: String, in hub: HarnessHub
  ) throws {
    let childWork =
      asksParent ? try Support.toolLine("AskParent", ["question": "どちらにしますか"]) : "!say 子の結果"
    Support.startSteerableTurn(
      try Support.toolLine(
        "Agent",
        ["agent": "worker", "group": "g1", "prompt": "!permission gate-child\n\(childWork)"])
        + "\n!say 前半\n!await-file \(gate)", in: hub)
  }

  private func startHub(
    kind: HarnessAgentKind = .claude,
    contextProvider: HarnessContextProvider = TrustingContextProvider(),
    launcher: HarnessAdapterLauncher? = nil,
    store: HarnessConversationStore? = nil
  ) throws -> HarnessHub {
    try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: kind, model: "fake-small",
          launcher: launcher ?? Support.fakeLauncher(defaultArgs: ["--steering"]),
          contextProvider: contextProvider, store: store))
    }
  }

  private func select(_ kind: HarnessAgentKind, in hub: HarnessHub) throws {
    if kind == hub.rootSession.kind {
      XCTAssertEqual(
        try Support.awaitMain { await hub.setModel("fake-large", origin: .manual) },
        .appliesNextTurn)
    } else {
      XCTAssertEqual(
        try Support.awaitMain {
          await hub.handoffRoot(to: kind, model: .explicit("fake-large"), origin: .manual)
        }, .appliesNextTurn)
    }
  }

  private func gatePath(_ name: String) -> String {
    TestScratch.caseDir.appendingPathComponent(name).path
  }

  private func open(_ gate: String) throws {
    try Data().write(to: URL(fileURLWithPath: gate))
  }

  private func rows(_ hub: HarnessHub) -> [String] {
    hub.entries(forSession: "s1").compactMap { entry in
      switch entry {
      case .delivered(let items, _): "利用者: " + items.map(\.shown).joined(separator: "＋")
      case .message(let text): text
      case .tool(let tool): "\(tool.title) \(tool.status.rawValue)"
      case .parentHandoff(let handoff): "引き継ぎ \(handoff.toKind.rawValue)"
      case .model(let model): "モデル \(model.result.rawValue) \(model.requested ?? "")"
      case .outcome(.completed(_, _, _, let meta)):
        "完了 \(meta?.kind?.rawValue ?? "") \(meta?.model ?? "")"
      case .outcome, .cancelled: "\(entry)"
      default: nil
      }
    }
  }
}
