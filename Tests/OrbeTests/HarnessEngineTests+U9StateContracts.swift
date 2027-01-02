import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  func testModelSwitchBlockerHasRunningTurnAndQueuedHumanInputsContracts() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    provider.skills["greet"] = .init(
      name: "greet", directory: "/skills/greet", body: "!say expanded-body")

    let hub = try HarnessHub.makeNew(Support.makeOptions(contextProvider: provider))
    defer { Support.shutdown(hub) }

    XCTAssertEqual(hub.modelSwitchBlocker, .notReady)
    XCTAssertFalse(hub.hasRunningTurn)
    XCTAssertEqual(hub.queuedHumanInputs, [])

    try Support.awaitMain { try await hub.startRootSession() }
    XCTAssertNil(hub.modelSwitchBlocker)
    XCTAssertFalse(hub.hasRunningTurn)
    XCTAssertEqual(hub.queuedHumanInputs, [])

    hub.submitHuman("!say quick-turn")
    XCTAssertEqual(hub.queuedHumanInputs, [], "アイドル通常送信の同期直後は送信待ち帯を出さない")
    XCTAssertTrue(hub.hasRunningTurn, "投入同期直後は hasStartingInbox により稼働中扱い")
    XCTAssertTrue(hub.isRootTurnActive)
    XCTAssertNil(hub.modelSwitchBlocker, "ターンの開始待ちはモデルの選択を阻まない")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "通常ターン完了で非稼働へ戻る")
    XCTAssertFalse(hub.isRootTurnActive)

    try verifyChildOnlyRunningAndQueuedHumanInputs(hub: hub)
    try verifyNonTurnWaitingAndDeadlockExcludeHasRunningTurn(hub: hub)

    hub.submitHuman("!permission gate-before-close")
    _ = try Support.waitForPermission(in: hub, title: "gate-before-close", sessionId: "s1")
    hub.submitHuman("!say queued-before-close")
    XCTAssertTrue(hub.isRootTurnActive)
    XCTAssertTrue(hub.hasRunningTurn)
    XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), ["!say queued-before-close"])

    hub.prepareShutdown(inquiryEnding: .closed)
    XCTAssertEqual(hub.modelSwitchBlocker, .closing)
    XCTAssertFalse(hub.hasRunningTurn)
    XCTAssertEqual(hub.queuedHumanInputs, [])
  }

  private func verifyChildOnlyRunningAndQueuedHumanInputs(hub: HarnessHub) throws {
    let s1Outcomes = Support.outcomeCount(in: hub, sessionId: "s1")
    hub.submitHuman(
      try Support.toolLine(
        "Agent", ["agent": "worker", "prompt": "!permission gate-s2\n!say from-child"]))
    let gateS2 = try Support.waitForPermission(in: hub, title: "gate-s2", sessionId: "s2")
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: s1Outcomes + 1)
    XCTAssertFalse(hub.isRootTurnActive, "親ターン終了後の子単独稼働中は、親のモデルをその場で切り替えられる")
    XCTAssertTrue(hub.hasRunningTurn, "子セッションのみ稼働中でも hasRunningTurn == true")
    XCTAssertFalse(hub.queuesHumanInput, "子セッションの稼働・確認待ちだけなら、送った文は予約にならない")

    let outcomesBefore = Support.outcomeCount(in: hub)
    hub.submitHuman("!permission gate-u9-queue")
    let gate = try Support.waitForPermission(in: hub, title: "gate-u9-queue", sessionId: "s1")
    XCTAssertTrue(hub.hasRunningTurn)
    XCTAssertTrue(hub.isRootTurnActive)

    try hub.answer(inquiryId: gateS2.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 1)
    hub.submitHuman("!say queued-plain")
    hub.submitHuman("/greet param1")
    XCTAssertEqual(
      hub.queuedHumanInputs.map(\.shown), ["!say queued-plain", "/greet param1"],
      ".childDone 混在時でも .human / .skill の表示原文 shown のみを順序どおり返す")

    try hub.answer(inquiryId: gate.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: outcomesBefore + 2)
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout)
    XCTAssertTrue(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.contains {
        $0.kind == .childDone && $0.shown.contains("from-child")
      },
      "対照: 判定時点で親受信箱に積まれていた .childDone が後続ターンへ配信されている")
    XCTAssertEqual(hub.queuedHumanInputs, [])
  }

  private func verifyNonTurnWaitingAndDeadlockExcludeHasRunningTurn(hub: HarnessHub) throws {
    let askUser = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "どちらですか", "header": "選択",
            "options": [["label": "A", "description": "案A"]], "multiSelect": false,
          ]
        ]
      ])
    hub.submitHuman(askUser)
    pumpMain(
      until: { hub.inquiries.count == 1 && hub.sessionSnapshot(id: "s1")?.state == .waitingUser },
      timeout: Support.timeout, "質問待ち到達")
    XCTAssertTrue(hub.hasActiveOrWaitingWork)
    XCTAssertFalse(hub.hasRunningTurn, "非ターン質問待ちではキーボード中断条件 hasRunningTurn == false")

    let outcomesBeforeAnswer = Support.outcomeCount(in: hub)
    try hub.answer(
      inquiryId: try XCTUnwrap(hub.currentInquiry?.id), with: .question(answers: ["A"]))
    Support.waitForOutcomes(in: hub, atLeast: outcomesBeforeAnswer + 1)
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout)

    let s1Outcomes = Support.outcomeCount(in: hub, sessionId: "s1")
    let askParent = try Support.toolLine("AskParent", ["question": "help"])
    hub.submitHuman(try Support.toolLine("Agent", ["agent": "worker", "prompt": askParent]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= s1Outcomes + 2
          && Support.outcomeCount(in: hub, sessionId: "s3") >= 1
          && !hub.deadlockedChildIds.isEmpty
      },
      timeout: Support.timeout, "親待ち膠着に到達")
    XCTAssertTrue(hub.hasActiveOrWaitingWork)
    XCTAssertFalse(hub.hasRunningTurn, "静止した膠着中はキーボード中断条件 hasRunningTurn == false")
  }

  func testSetModelRejectsUnknownValueWithSanitizationAndEmptyFallback() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions())
    }
    defer { Support.shutdown(hub) }

    let dirtyResult = try Support.awaitMain {
      await hub.setModel("\u{1B}[31mbad\u{202E}\nval\u{E0041}\u{1B}[0m", origin: .manual)
    }
    let expectedDirty = "モデル「bad val」は現在の選択肢に存在しません。"
    XCTAssertEqual(dirtyResult, .rejected(expectedDirty))
    XCTAssertEqual(latestRejectedModelError(in: hub), expectedDirty)

    let blankResult = try Support.awaitMain {
      await hub.setModel(" \u{202E}\u{001B}[31m\n\u{0007}\u{E0041} ", origin: .manual)
    }
    let expectedBlank = "モデル「（空）」は現在の選択肢に存在しません。"
    XCTAssertEqual(blankResult, .rejected(expectedBlank))
    XCTAssertEqual(latestRejectedModelError(in: hub), expectedBlank)

    let longValue = String(repeating: "m", count: HarnessTextSanitizer.defaultTitleLimit + 50)
    let longResult = try Support.awaitMain { await hub.setModel(longValue, origin: .manual) }
    let capped = String(repeating: "m", count: HarnessTextSanitizer.defaultTitleLimit)
    let expectedLong = "モデル「\(capped)」は現在の選択肢に存在しません。"
    XCTAssertEqual(longResult, .rejected(expectedLong))
    XCTAssertEqual(latestRejectedModelError(in: hub), expectedLong)
  }

  private func latestRejectedModelError(in hub: HarnessHub) -> String? {
    hub.entries(forSession: "s1").compactMap { entry -> String? in
      if case .model(let model) = entry, model.result == .rejected { model.error } else { nil }
    }.last
  }
}
