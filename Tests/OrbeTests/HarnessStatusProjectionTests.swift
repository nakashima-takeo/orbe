import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessStatusProjection` の 6 段優先順位（問い合わせ > 能動作業 > 未読完了 > 既読膠着 > 受動待ち > 待機）・
/// メッセージ無害化、`HarnessHub+Quiesce` の完了＋膠着同時発火時の単一 `unreadCompletionChanged`、
/// および `HarnessTabBody` の `stateChangedAt` 据え置き・`.fatal` 単一投影消去を守る。
///
/// 壊れると何が起きるか。問い合わせ待ちが作業中で隠れる。既読にした相互待ち膠着が `working` へ戻ったり
/// 完了済み子セッションで `done` が永久残留したりする。前面タブで `done → idle` が二重 emit される。
/// 同一状態内の問い合わせ継続や既読消費で経過時刻がリセットされる。
@MainActor
final class HarnessStatusProjectionTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  private func makeWorkerProvider() -> StubHarnessContextProvider {
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: HarnessRoleIdentity(name: "worker", source: .user),
        instructions: "work"))
    return provider
  }

  /// 6 段の優先順位と文言優先（permission / question / deadlock / turnFailed / finalMessage / サニタイズ）を
  /// 実 `HarnessHub` の遷移を通して検証する。
  func testStatusProjectionPriorityAllSixTiersAndMessageSanitization() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let provider = makeWorkerProvider()
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(contextProvider: provider))
    }

    // 優先 6: 初期 idle。
    XCTAssertEqual(
      HarnessStatusProjection.derive(from: hub),
      HarnessStatusProjection(state: "idle", message: nil, inquirySessionId: nil, inquiryCount: 0))

    // 優先 3: 通常完了（制御文字・改行はサニタイズ）→ 既読で idle。
    hub.submitHuman("!say  hello\u{0007}world  ")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(
      HarnessStatusProjection.derive(from: hub),
      HarnessStatusProjection(
        state: "done", message: .text("helloworld"), inquirySessionId: nil, inquiryCount: 0))
    hub.consumeUnreadCompletion()
    XCTAssertEqual(HarnessStatusProjection.derive(from: hub)?.state, "idle")

    // 優先 3: 親ターン失敗 → .turnFailed。
    let beforeFail = Support.outcomeCount(in: hub)
    hub.submitHuman("!stop max_tokens")
    Support.waitForOutcomes(in: hub, atLeast: beforeFail + 1)
    XCTAssertEqual(HarnessStatusProjection.derive(from: hub)?.message, .turnFailed)
    hub.consumeUnreadCompletion()

    try verifyQuestionWaitingAndChildWaitingChildAndDoneNonResidue(hub: hub)
    try verifyWaitingBeatsWorkingAndPureWorkingProjection(hub: hub)
    try verifyDeadlockDoneAndReadDeadlockStaysIdle(hub: hub)

    // closing で nil（clear）。
    hub.prepareShutdown()
    XCTAssertNil(HarnessStatusProjection.derive(from: hub), "closing 中は nil を返す")
  }

  /// 親ターン完了と子の親待ち膠着が同時に成立しても、`.deadlock` 追記後に `unreadCompletionChanged(true)` が
  /// ちょうど 1 回だけ発火し、前面同期消費でも `done → idle` が重複しない。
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

    // 子が AskParent で親を待ち、親は通常終了して相互待ち膠着＋親完了が同時成立する。
    let askParent = try Support.toolLine("AskParent", ["question": "need guidance"])
    let startChild = try Support.toolLine("Agent", ["role": "worker", "prompt": askParent])
    hub.submitHuman(startChild)
    pumpMain(until: { !hub.deadlockedChildIds.isEmpty }, "相互待ち膠着の成立")

    XCTAssertEqual(unreadTrueCount, 1, "完了＋膠着同時成立でも unreadCompletionChanged(true) は 1 回")
    XCTAssertEqual(deadlockRecordedAtEmit, [true], ".deadlock 追記後に通知される")
    XCTAssertEqual(transitions, ["working", "done", "idle"], "前面同期消費で done → idle が重複しない")
  }

  /// `HarnessTabBody` は同一状態内の問い合わせ継続（`waiting → waiting`）で `stateChangedAt` を据え置き、`consumeDoneState()` の
  /// `done → idle` でも時刻を据え置き、`.fatal` による投影消去（`clear`）を最大 1 回だけ通知する。
  /// 問い合わせが解消した後の `requestFocusInquiry` は保留を残さない。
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

    // 2 子が両方許可待ち（inquiryCount == 2）に揃った後に clock を進めて 1 件を回答し、
    // 決定論的に waiting → waiting（2 → 1）の stateChangedAt 据え置きを検証する。
    clock = Date(timeIntervalSince1970: 2_000)
    let a = try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission first-p"])
    let b = try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission second-p"])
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

    // 残り 1 件を回答して done（clock = 4000）→ clock = 5000 で consumeDoneState() しても時刻据え置き。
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

    // .fatal で投影消去（clear）が最大 1 回だけ通知される。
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

  /// `onFocusInquiry` 未設定時の `HarnessTabBody` 単体契約:
  /// 保留 ID 保持・非先頭優先一致・`waiting → waiting` 繰り上がりでの解消済み保留掃除・先頭フォールバック・閉鎖時拒否。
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

    let c1 = try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission hold-one"])
    let c2 = try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission hold-two"])
    hub.submitHuman("\(c1)\n\(c2)")
    _ = try Support.waitForPermission(in: hub, title: "hold-one")
    _ = try Support.waitForPermission(in: hub, title: "hold-two")
    pumpMain(until: { body.projectedStatus?.inquiryCount == 2 }, "2 件の問い合わせが揃う")

    let head = try XCTUnwrap(hub.currentInquiry)
    let next = try XCTUnwrap(hub.inquiries.first { $0.sessionId != head.sessionId })

    // onFocusInquiry 未設定時は非先頭指定もそのまま保留し、consume で取り出す。
    body.requestFocusInquiry(preferredSessionId: next.sessionId)
    XCTAssertEqual(body.pendingFocusInquirySessionId, next.sessionId)
    XCTAssertEqual(body.consumePendingFocusInquirySessionId(), next.sessionId)
    XCTAssertNil(body.pendingFocusInquirySessionId)

    // 先頭問い合わせを保留した状態で先頭を回答すると、recomputeProjection が解消済み保留を掃除する。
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

    // 解消済みセッション指定は最新先頭へフォールバックし、閉鎖後は保留を残さない。
    body.requestFocusInquiry(preferredSessionId: head.sessionId)
    XCTAssertEqual(body.pendingFocusInquirySessionId, next.sessionId)
    body.detachForClose()
    body.requestFocusInquiry(preferredSessionId: next.sessionId)
    XCTAssertNil(body.pendingFocusInquirySessionId, "閉鎖済みボディでは保留を残さない")
  }

  // MARK: - Helpers

  private func verifyQuestionWaitingAndChildWaitingChildAndDoneNonResidue(hub: HarnessHub) throws {
    // 優先 1: AskUserQuestion の header フォールバック。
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

    // 優先 1 > 2 > 5 > 6: 子が許可待ち→回答→子 .done 残存でも親既読で idle。
    let beforeChild = Support.outcomeCount(in: hub)
    let call = try Support.toolLine(
      "Agent", ["role": "worker", "prompt": "!permission child-gate\n!say child-done"])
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

  /// 最優先契約「優先 1（問い合わせ待ち） > 優先 2（能動作業）」と優先 2（`"working"`, `message == nil`）を直接検証する。
  private func verifyWaitingBeatsWorkingAndPureWorkingProjection(hub: HarnessHub) throws {
    let askChild = try Support.toolLine(
      "Agent", ["role": "worker", "prompt": "!permission p1-win"])
    let busyChild = try Support.toolLine("Agent", ["role": "worker", "prompt": "!say busy\n!hang"])
    hub.submitHuman("\(askChild)\n\(busyChild)")
    let permInq = try Support.waitForPermission(in: hub, title: "p1-win")
    pumpMain(
      until: {
        hub.sessions.contains {
          $0.id != "s1" && $0.id != permInq.sessionId && $0.state == .working
        }
      },
      "別の子が能動作業（.working）へ到達")

    // 優先 1 > 優先 2: 問い合わせ待ちと能動作業が同時成立しても waiting が勝つ。
    XCTAssertEqual(
      HarnessStatusProjection.derive(from: hub),
      HarnessStatusProjection(
        state: "waiting", message: .text("p1-win"),
        inquirySessionId: permInq.sessionId, inquiryCount: 1),
      "問い合わせ待ちと能動作業の同時成立では優先 1（waiting）が優先 2（working）に勝つ")

    // 優先 2 直接検証: 問い合わせ解消後は能動作業のみが残り working / message == nil となる。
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
    let call = try Support.toolLine("Agent", ["role": "worker", "prompt": askParent])
    hub.submitHuman(call)
    pumpMain(until: { !hub.deadlockedChildIds.isEmpty && hub.hasUnreadCompletion }, "膠着成立")

    // 優先 3: 未読膠着は done + .deadlock。
    let unread = try XCTUnwrap(HarnessStatusProjection.derive(from: hub))
    XCTAssertEqual(unread.state, "done")
    XCTAssertEqual(unread.message, .deadlock)

    // 優先 4: 既読膠着は子が .waitingParent を持っていても working に戻らず idle。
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
