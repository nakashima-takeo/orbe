import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessHub` の u9 公開状態契約——`modelSwitchBlocker` 4 分類、中断専用述語
/// `hasRunningTurn`（子単独稼働を含み、非ターン質問待ち・静止膠着を除外）、および
/// 待機中限定 `queuedHumanInputs`（アイドル送信・`.childDone` 混在を除外）を守る。
///
/// 壊れると何が起きるか。確認ドックや静止膠着中にキーボード中断が誤爆する、
/// 子単独稼働中に中断できなくなる、アイドル送信や子報告ごとに送信待ち帯が誤表示される。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// `modelSwitchBlocker` の状態分類、`hasRunningTurn`（子単独稼働を含み非ターン質問待ち・
  /// 膠着を除外）、`queuedHumanInputs`（アイドル送信と `.childDone` を除外）、および
  /// 稼働中＋待機入力ありからの `prepareShutdown()` 同期遷移を守る。
  func testModelSwitchBlockerHasRunningTurnAndQueuedHumanInputsContracts() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))
    provider.skills["greet"] = .init(
      name: "greet", directory: "/skills/greet", body: "!say expanded-body")

    let hub = try HarnessHub.makeNew(Support.makeOptions(contextProvider: provider))
    defer { Support.shutdown(hub) }

    // 1. 未接続（makeNew 直後）
    XCTAssertEqual(hub.modelSwitchBlocker, .notReady)
    XCTAssertFalse(hub.hasRunningTurn)
    XCTAssertEqual(hub.queuedHumanInputs, [])

    try Support.awaitMain { try await hub.startRootSession() }
    XCTAssertNil(hub.modelSwitchBlocker)
    XCTAssertFalse(hub.hasRunningTurn)
    XCTAssertEqual(hub.queuedHumanInputs, [])

    // 2. アイドル通常送信の同期直後: queuedHumanInputs は明滅しない（対: hasRunningTurn / .turnActive は同期に立つ）。
    hub.submitHuman("!say quick-turn")
    XCTAssertEqual(hub.queuedHumanInputs, [], "アイドル通常送信の同期直後は送信待ち帯を出さない")
    XCTAssertTrue(hub.hasRunningTurn, "投入同期直後は hasStartingInbox により稼働中扱い")
    XCTAssertEqual(hub.modelSwitchBlocker, .turnActive)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "通常ターン完了で非稼働へ戻る")
    XCTAssertNil(hub.modelSwitchBlocker)

    try verifyChildOnlyRunningAndQueuedHumanInputs(hub: hub)
    try verifyNonTurnWaitingAndDeadlockExcludeHasRunningTurn(hub: hub)

    // 5. 稼働中＋待機入力ありからの閉鎖同期遷移（対照状態から closing へ落ちることを検証）。
    hub.submitHuman("!permission gate-before-close")
    _ = try Support.waitForPermission(in: hub, title: "gate-before-close", sessionId: "s1")
    hub.submitHuman("!say queued-before-close")
    XCTAssertEqual(hub.modelSwitchBlocker, .turnActive)
    XCTAssertTrue(hub.hasRunningTurn)
    XCTAssertEqual(hub.queuedHumanInputs, ["!say queued-before-close"])

    hub.prepareShutdown()
    XCTAssertEqual(hub.modelSwitchBlocker, .closing)
    XCTAssertFalse(hub.hasRunningTurn)
    XCTAssertEqual(hub.queuedHumanInputs, [])
  }

  // MARK: - Helpers

  private func verifyChildOnlyRunningAndQueuedHumanInputs(hub: HarnessHub) throws {
    // 親ターン終了後に子セッションのみ稼働中: modelSwitchBlocker == nil でも hasRunningTurn == true。
    let s1Outcomes = Support.outcomeCount(in: hub, sessionId: "s1")
    hub.submitHuman(
      try Support.toolLine(
        "Agent", ["role": "worker", "prompt": "!permission gate-s2\n!say from-child"]))
    let gateS2 = try Support.waitForPermission(in: hub, title: "gate-s2", sessionId: "s2")
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: s1Outcomes + 1)
    XCTAssertNil(hub.modelSwitchBlocker, "親ターン終了後の子単独稼働中は親モデル切替を阻まない")
    XCTAssertTrue(hub.hasRunningTurn, "子セッションのみ稼働中でも hasRunningTurn == true")
    XCTAssertFalse(hub.queuesHumanInput, "子セッションの稼働・確認待ちだけなら、送った文は予約にならない")

    let outcomesBefore = Support.outcomeCount(in: hub)
    hub.submitHuman("!permission gate-u9-queue")
    let gate = try Support.waitForPermission(in: hub, title: "gate-u9-queue", sessionId: "s1")
    XCTAssertTrue(hub.hasRunningTurn)
    XCTAssertEqual(hub.modelSwitchBlocker, .turnActive)

    // 親ターン進行中に子を完了させて .childDone を親受信箱へ混在させても queuedHumanInputs から除外される。
    try hub.answer(inquiryId: gateS2.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 1)
    hub.submitHuman("!say queued-plain")
    hub.submitHuman("/greet param1")
    XCTAssertEqual(
      hub.queuedHumanInputs, ["!say queued-plain", "/greet param1"],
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
    // 非ターン質問待ち（AskUserQuestion 完了後の .waitingUser）: hasActiveOrWaitingWork は true だが hasRunningTurn は false。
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

    // 静止した親待ち膠着: deadlockedChildIds 非空・hasActiveOrWaitingWork == true でも hasRunningTurn == false。
    let s1Outcomes = Support.outcomeCount(in: hub, sessionId: "s1")
    let askParent = try Support.toolLine("AskParent", ["question": "help"])
    hub.submitHuman(try Support.toolLine("Agent", ["role": "worker", "prompt": askParent]))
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

  /// `setModel(_:)` の選択肢不在拒否経路で、未無害化の `value` を無害化・有界化し、
  /// 無害化後空文字を `"（空）"` へフォールバックして返り値と永続履歴の双方へ記録する。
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
