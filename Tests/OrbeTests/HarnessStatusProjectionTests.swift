import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessStatusProjectionTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  private func makeWorkerProvider() -> StubHarnessContextProvider {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(
      HarnessAgentDefinition(
        identity: HarnessAgentIdentity(name: "worker", source: .user),
        instructions: "work"))
    return provider
  }

  func testStatusProjectionPriorityAllSixTiersAndMessageSanitization() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let provider = makeWorkerProvider()
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(contextProvider: provider))
    }

    XCTAssertEqual(
      HarnessStatusProjection.derive(from: hub),
      HarnessStatusProjection(state: "idle", message: nil, inquirySessionId: nil, inquiryCount: 0))

    hub.submitHuman("!say  hello\u{0007}world  ")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(
      HarnessStatusProjection.derive(from: hub),
      HarnessStatusProjection(
        state: "done", message: .text("helloworld"), inquirySessionId: nil, inquiryCount: 0))
    hub.consumeUnreadCompletion()
    XCTAssertEqual(HarnessStatusProjection.derive(from: hub)?.state, "idle")

    let beforeFail = Support.outcomeCount(in: hub)
    hub.submitHuman("!stop max_tokens")
    Support.waitForOutcomes(in: hub, atLeast: beforeFail + 1)
    XCTAssertEqual(HarnessStatusProjection.derive(from: hub)?.message, .turnFailed)
    hub.consumeUnreadCompletion()

    try verifyQuestionWaitingAndChildWaitingChildAndDoneNonResidue(hub: hub)
    try verifyWaitingBeatsWorkingAndPureWorkingProjection(hub: hub)
    try verifyDeadlockDoneAndReadDeadlockStaysIdle(hub: hub)

    hub.prepareShutdown()
    XCTAssertNil(HarnessStatusProjection.derive(from: hub), "closing 中は nil を返す")
  }

  func testTurnEndAndDeadlockEmitUnreadCompletionOnceAfterDeadlockEntry() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let provider = makeWorkerProvider()
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(contextProvider: provider))
    }

    var unreadTrueCount = 0
    var deadlockRecordedAtEmit: [Bool] = []
    _ = hub.addObserver { event in
      guard case .unreadCompletionChanged(let unread) = event, unread else { return }
      unreadTrueCount += 1
      let hasDeadlock = hub.entries(forSession: "s1").contains {
        if case .deadlock = $0 { return true }
        return false
      }
      deadlockRecordedAtEmit.append(hasDeadlock)
    }

    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: TestScratch.caseDir.path, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    var transitions: [String?] = []
    body.onProjectionChange = { change in
      if change.previousState != change.current?.state {
        transitions.append(change.current?.state)
      }
      if change.current?.state == "done" {
        body.consumeDoneState()
      }
    }
    body.attachHub(hub)
    transitions.removeAll()

    let askParent = try Support.toolLine("AskParent", ["question": "need guidance"])
    let startChild = try Support.toolLine("Agent", ["agent": "worker", "prompt": askParent])
    hub.submitHuman(startChild)
    pumpMain(until: { !hub.deadlockedChildIds.isEmpty }, "相互待ち膠着の成立")

    XCTAssertEqual(unreadTrueCount, 1, "完了＋膠着同時成立でも unreadCompletionChanged(true) は 1 回")
    XCTAssertEqual(deadlockRecordedAtEmit, [true], ".deadlock 追記後に通知される")
    XCTAssertEqual(transitions, ["working", "done", "idle"], "前面同期消費で done → idle が重複しない")
  }

  func testHarnessTabBodyPreservesTimestampOnSameStateAndDoneConsumeAndClearsOnceOnFatal() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let provider = makeWorkerProvider()
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(contextProvider: provider))
    }

    var clock = Date(timeIntervalSince1970: 1_000)
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: TestScratch.caseDir.path, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    body.now = { clock }
    var clearEmits = 0
    body.onProjectionChange = { change in
      if change.current == nil { clearEmits += 1 }
    }
    body.attachHub(hub)

    clock = Date(timeIntervalSince1970: 2_000)
    let a = try Support.toolLine("Agent", ["agent": "worker", "prompt": "!permission first-p"])
    let b = try Support.toolLine("Agent", ["agent": "worker", "prompt": "!permission second-p"])
    hub.submitHuman("\(a)\n\(b)")
    let firstInq = try Support.waitForPermission(in: hub, title: "first-p")
    let secondInq = try Support.waitForPermission(in: hub, title: "second-p")
    pumpMain(until: { body.projectedStatus?.inquiryCount == 2 }, "2 件の問い合わせが投影に揃う")
    let firstWaitingAt = try XCTUnwrap(body.projectedStatus?.stateChangedAt)

    clock = Date(timeIntervalSince1970: 3_000)
    try hub.answer(inquiryId: firstInq.id, with: .permission(optionId: "allow"))
    pumpMain(until: { body.projectedStatus?.inquiryCount == 1 }, "1 件回答で waiting 2 → 1")
    XCTAssertEqual(body.projectedStatus?.state, "waiting")
    XCTAssertEqual(body.projectedStatus?.inquiryCount, 1)
    XCTAssertEqual(
      body.projectedStatus?.stateChangedAt, firstWaitingAt,
      "同値 waiting 継続（2 → 1）は stateChangedAt を据え置く")

    clock = Date(timeIntervalSince1970: 4_000)
    try hub.answer(inquiryId: secondInq.id, with: .permission(optionId: "allow"))
    pumpMain(until: { body.projectedStatus?.state == "done" }, "done 到達")
    let doneAt = try XCTUnwrap(body.projectedStatus?.stateChangedAt)

    clock = Date(timeIntervalSince1970: 5_000)
    body.consumeDoneState()
    XCTAssertEqual(body.projectedStatus?.state, "idle")
    XCTAssertEqual(
      body.projectedStatus?.stateChangedAt, doneAt,
      "consumeDoneState() による done → idle は stateChangedAt を据え置く")
    body.requestFocusInquiry(preferredSessionId: secondInq.sessionId)
    XCTAssertNil(body.pendingFocusInquirySessionId, "問い合わせ待ちでないタブでは保留を残さない")

    hub.submitHuman("!crash 1 fatal-boom")
    pumpMain(
      until: {
        if case .failed = body.binding { return true }
        return false
      },
      ".fatal 遷移")
    XCTAssertNil(body.projectedStatus)
    XCTAssertEqual(clearEmits, 1, ".fatal 時の投影消去（clear）は最大 1 回")
    XCTAssertNotNil(body.lastFatalSnapshot, ".fatal 切り離し直前の確定履歴スナップショットを保持する")
  }

  func testHarnessTabBodyPendingFocusInquiryHoldAndRolloverWithoutHandler() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let provider = makeWorkerProvider()
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(contextProvider: provider))
    }

    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: TestScratch.caseDir.path, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    body.attachHub(hub)

    let c1 = try Support.toolLine("Agent", ["agent": "worker", "prompt": "!permission hold-one"])
    let c2 = try Support.toolLine("Agent", ["agent": "worker", "prompt": "!permission hold-two"])
    hub.submitHuman("\(c1)\n\(c2)")
    _ = try Support.waitForPermission(in: hub, title: "hold-one")
    _ = try Support.waitForPermission(in: hub, title: "hold-two")
    pumpMain(until: { body.projectedStatus?.inquiryCount == 2 }, "2 件の問い合わせが揃う")

    let head = try XCTUnwrap(hub.currentInquiry)
    let next = try XCTUnwrap(hub.inquiries.first { $0.sessionId != head.sessionId })

    body.requestFocusInquiry(preferredSessionId: next.sessionId)
    XCTAssertEqual(body.pendingFocusInquirySessionId, next.sessionId)
    XCTAssertEqual(body.consumePendingFocusInquirySessionId(), next.sessionId)
    XCTAssertNil(body.pendingFocusInquirySessionId)

    body.requestFocusInquiry(preferredSessionId: head.sessionId)
    XCTAssertEqual(body.pendingFocusInquirySessionId, head.sessionId)
    try hub.answer(inquiryId: head.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: {
        body.projectedStatus?.state == "waiting"
          && body.projectedStatus?.inquirySessionId == next.sessionId
      },
      "先頭解消で次問い合わせへ繰り上がり")
    XCTAssertNil(body.pendingFocusInquirySessionId, "解消済み保留が recomputeProjection で掃除される")

    body.requestFocusInquiry(preferredSessionId: head.sessionId)
    XCTAssertEqual(body.pendingFocusInquirySessionId, next.sessionId)
    body.detachForClose()
    body.requestFocusInquiry(preferredSessionId: next.sessionId)
    XCTAssertNil(body.pendingFocusInquirySessionId, "閉鎖済みボディでは保留を残さない")
  }

  private func verifyQuestionWaitingAndChildWaitingChildAndDoneNonResidue(hub: HarnessHub) throws {
    let askHeader = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "header": "確認見出し", "question": "   ",
            "options": [["label": "A", "description": "案A"]], "multiSelect": false,
          ]
        ]
      ])
    hub.submitHuman(askHeader)
    pumpMain(until: { !hub.inquiries.isEmpty }, "AskUserQuestion 到達")
    let qProj = try XCTUnwrap(HarnessStatusProjection.derive(from: hub))
    XCTAssertEqual(qProj.state, "waiting")
    XCTAssertEqual(qProj.message, .text("確認見出し"), "question 空時は header へフォールバック")
    XCTAssertEqual(qProj.inquirySessionId, "s1")
    XCTAssertEqual(qProj.inquiryCount, 1)
    let qId = try XCTUnwrap(hub.currentInquiry?.id)
    let beforeQDone = Support.outcomeCount(in: hub)
    try hub.answer(inquiryId: qId, with: .question(answers: ["A"]))
    Support.waitForOutcomes(in: hub, atLeast: beforeQDone + 1)
    hub.consumeUnreadCompletion()

    let beforeChild = Support.outcomeCount(in: hub)
    let call = try Support.toolLine(
      "Agent", ["agent": "worker", "prompt": "!permission child-gate\n!say child-done"])
    hub.submitHuman(call)
    let childInq = try Support.waitForPermission(in: hub, title: "child-gate")
    let waitProj = try XCTUnwrap(HarnessStatusProjection.derive(from: hub))
    XCTAssertEqual(waitProj.state, "waiting")
    XCTAssertEqual(waitProj.inquirySessionId, childInq.sessionId)
    XCTAssertEqual(waitProj.message, .text("child-gate"))

    try hub.answer(inquiryId: childInq.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: beforeChild + 1)
    pumpMain(until: { hub.hasUnreadCompletion }, "親完了の未読フラグ")
    hub.consumeUnreadCompletion()
    XCTAssertEqual(
      HarnessStatusProjection.derive(from: hub)?.state, "idle",
      "完了済み子セッション .done が残っても親既読後は done が残留せず idle になる")
  }

  private func verifyWaitingBeatsWorkingAndPureWorkingProjection(hub: HarnessHub) throws {
    let askChild = try Support.toolLine(
      "Agent", ["agent": "worker", "prompt": "!permission p1-win"])
    let busyChild = try Support.toolLine(
      "Agent", ["agent": "worker", "prompt": "!say busy\n!hang"])
    hub.submitHuman("\(askChild)\n\(busyChild)")
    let permInq = try Support.waitForPermission(in: hub, title: "p1-win")
    pumpMain(
      until: {
        hub.sessions.contains {
          $0.id != "s1" && $0.id != permInq.sessionId && $0.state == .working
        }
      },
      "別の子が能動作業（.working）へ到達")

    XCTAssertEqual(
      HarnessStatusProjection.derive(from: hub),
      HarnessStatusProjection(
        state: "waiting", message: .text("p1-win"),
        inquirySessionId: permInq.sessionId, inquiryCount: 1),
      "問い合わせ待ちと能動作業の同時成立では優先 1（waiting）が優先 2（working）に勝つ")

    try hub.answer(inquiryId: permInq.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: {
        hub.inquiries.isEmpty
          && hub.sessions.contains {
            $0.id != "s1" && $0.id != permInq.sessionId && $0.state == .working
          }
      },
      "問い合わせ解消後に能動作業子のみが継続")
    XCTAssertEqual(
      HarnessStatusProjection.derive(from: hub),
      HarnessStatusProjection(
        state: "working", message: nil, inquirySessionId: nil, inquiryCount: 0),
      "能動作業中の投影は優先 2（working, message == nil）になる")

    _ = hub.interrupt()
    pumpMain(
      until: {
        !hub.sessions.contains {
          $0.state == .working || $0.state == .connecting || $0.state == .permission
        }
      },
      "interrupt 後の静止復帰")
    hub.consumeUnreadCompletion()
  }

  private func verifyDeadlockDoneAndReadDeadlockStaysIdle(hub: HarnessHub) throws {
    let askParent = try Support.toolLine("AskParent", ["question": "stuck"])
    let call = try Support.toolLine("Agent", ["agent": "worker", "prompt": askParent])
    hub.submitHuman(call)
    pumpMain(until: { !hub.deadlockedChildIds.isEmpty && hub.hasUnreadCompletion }, "膠着成立")

    let unread = try XCTUnwrap(HarnessStatusProjection.derive(from: hub))
    XCTAssertEqual(unread.state, "done")
    XCTAssertEqual(unread.message, .deadlock)

    hub.consumeUnreadCompletion()
    XCTAssertTrue(
      hub.sessions.contains { $0.state == .waitingParent },
      "前提: 子の .waitingParent が残存している")
    XCTAssertEqual(
      HarnessStatusProjection.derive(from: hub),
      HarnessStatusProjection(state: "idle", message: nil, inquirySessionId: nil, inquiryCount: 0),
      "既読膠着は優先 4 で idle になり受動 working へ戻らない")
  }
}
