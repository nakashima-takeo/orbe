import XCTest

@testable import orbe_report

/// orbe-report の stdin JSON 解釈（ReportLogic）の契約を固定する。
/// claude / agy はバックグラウンド作業を残してターンを終えられるため、Stop hook の
/// `background_tasks` に running があるか、`fullyIdle` が false なら done を working に読み替える。
final class ReportLogicTests: XCTestCase {
  // MARK: effectiveState

  /// done + running な bg 作業が 1 つでもあれば working（Bash・サブエージェント・混在のどれでも）。
  func testDoneWithAnyRunningTaskBecomesWorking() {
    for tasks: [[String: Any]] in [
      [["id": "b1", "type": "shell", "status": "running", "command": "sleep 120"]],
      [["id": "a1", "type": "subagent", "status": "running", "agent_type": "general-purpose"]],
      [
        ["id": "b1", "type": "shell", "status": "completed"],
        ["id": "a1", "type": "subagent", "status": "running"],
      ],
    ] {
      XCTAssertEqual(
        effectiveState("done", stdin: ["session_id": "s1", "background_tasks": tasks]), "working",
        "\(tasks)")
    }
  }

  /// running が無ければ done のまま——空配列（全作業完了後の Stop）・completed のみ・
  /// background_tasks 欠落（codex / agy の経路）・stdin なし。
  func testDoneWithoutRunningTasksStaysDone() {
    XCTAssertEqual(effectiveState("done", stdin: ["background_tasks": [[String: Any]]()]), "done")
    XCTAssertEqual(
      effectiveState(
        "done", stdin: ["background_tasks": [["id": "b1", "type": "shell", "status": "completed"]]]),
      "done")
    XCTAssertEqual(effectiveState("done", stdin: ["session_id": "s1"]), "done")
    XCTAssertEqual(effectiveState("done", stdin: nil), "done")
  }

  /// done + background_tasks が配列でない型 → done（キャスト失敗は誤 working に倒さない）。
  func testDoneWithMalformedBackgroundTasksStaysDone() {
    XCTAssertEqual(effectiveState("done", stdin: ["background_tasks": "running"]), "done")
    XCTAssertEqual(
      effectiveState("done", stdin: ["background_tasks": [["status": 1]]]), "done")
  }

  /// agy の Stop の fullyIdle が false（バックグラウンドのコマンドやサブエージェントが残る）なら working。
  func testDoneThatIsNotFullyIdleBecomesWorking() {
    XCTAssertEqual(
      effectiveState("done", stdin: ["conversationId": "c-1", "fullyIdle": false]), "working")
  }

  /// fullyIdle が true・真偽値でない型は done のまま（欠落は上の running が無い場合のテストが持つ）。
  func testDoneThatIsFullyIdleOrWithoutABooleanStaysDone() {
    XCTAssertEqual(effectiveState("done", stdin: ["fullyIdle": true]), "done")
    XCTAssertEqual(effectiveState("done", stdin: ["fullyIdle": "false"]), "done")
  }

  /// done 以外の state は running があっても不変。
  func testNonDoneStateIsUnchanged() {
    let obj: [String: Any] = [
      "background_tasks": [["id": "b1", "type": "shell", "status": "running"]],
      "fullyIdle": false,
    ]
    XCTAssertEqual(effectiveState("working", stdin: obj), "working")
    XCTAssertEqual(effectiveState("waiting", stdin: obj), "waiting")
  }

  // MARK: endReason(from:)

  /// SessionEnd の `reason` を、文言と同じ無害化（制御文字の除去・trim）を通して運ぶ。
  func testEndReasonIsExtractedAndSanitized() {
    XCTAssertEqual(endReason(from: ["reason": "logout"]), "logout")
    XCTAssertEqual(endReason(from: ["reason": " \u{07}clear\u{00} \n"]), "clear")
  }

  /// 欠落・空・非文字列・stdin なしは nil（他の hook・他の CLI の経路）。
  func testEndReasonIsNilWhenAbsentOrEmpty() {
    XCTAssertNil(endReason(from: ["session_id": "s1"]))
    XCTAssertNil(endReason(from: ["reason": ""]))
    XCTAssertNil(endReason(from: ["reason": "   "]))
    XCTAssertNil(endReason(from: ["reason": 1]))
    XCTAssertNil(endReason(from: nil))
  }

  // MARK: sessionId(from:)

  /// claude/codex の "session_id" を返す。
  func testSessionIdFromSessionIdKey() {
    XCTAssertEqual(sessionId(from: ["session_id": "s1"]), "s1")
  }

  /// agy の "conversationId" へフォールバックする。
  func testSessionIdFallsBackToConversationId() {
    XCTAssertEqual(sessionId(from: ["conversationId": "c1"]), "c1")
  }

  /// どちらも無し・空文字・nil obj は nil。
  func testSessionIdMissingIsNil() {
    XCTAssertNil(sessionId(from: [:]))
    XCTAssertNil(sessionId(from: ["session_id": ""]))
    XCTAssertNil(sessionId(from: nil))
  }

  // MARK: isSubagentReport

  /// サブエージェントの PostToolBatch（親と同じ session_id・agent_id を持つ）は報告しない。
  func testSubagentBatchIsFiltered() {
    let obj: [String: Any] = [
      "session_id": "s1",
      "hook_event_name": "PostToolBatch",
      "agent_id": "a1",
      "agent_type": "general-purpose",
      "tool_calls": [["tool_name": "Bash", "tool_use_id": "toolu_1"]],
    ]
    XCTAssertTrue(isSubagentReport(obj))
  }

  /// agy のサブエージェント（conversationId と rootConversationId がともに非空で不一致）は報告しない。
  func testAgySubagentWithDifferentRootConversationIdIsFiltered() {
    XCTAssertTrue(isSubagentReport(["conversationId": "c1", "rootConversationId": "p1"]))
  }

  /// agy の親会話（conversationId と rootConversationId が一致）は偽（rootConversationId の存在だけで落とさない）。
  func testAgyParentConversationMatchingRootIsNotFiltered() {
    XCTAssertFalse(isSubagentReport(["conversationId": "p1", "rootConversationId": "p1"]))
  }

  /// サブエージェントに該当しない payload は偽——claude 本体・codex・`rootConversationId` を持たない
  /// 旧版 agy の報告経路を素通しする。
  func testMainSessionAndLegacyAgyReportsAreNotFiltered() {
    XCTAssertFalse(
      isSubagentReport([
        "session_id": "s1",
        "hook_event_name": "PostToolBatch",
        "tool_calls": [["tool_name": "Bash", "tool_use_id": "toolu_1"]],
      ]))
    XCTAssertFalse(isSubagentReport(["session_id": "s1", "hook_event_name": "PermissionRequest"]))
    XCTAssertFalse(isSubagentReport(["conversationId": "c1"]))
  }

  /// `agent_type` 単独では偽。`--agent` 起動の本体スレッドが `agent_id` 無しでこれを持つため、
  /// `agent_type` で判定するとそのセッションの報告が丸ごと落ちる。
  func testAgentTypeAloneIsNotSubagent() {
    XCTAssertFalse(isSubagentReport(["session_id": "s1", "agent_type": "general-purpose"]))
  }

  /// 片方の欠落・空文字・型不一致・nil obj は偽（誤って報告を落とさない）。
  func testSubagentReportMalformedIsFalse() {
    XCTAssertFalse(isSubagentReport(["agent_id": ""]))
    XCTAssertFalse(isSubagentReport(["agent_id": 1]))
    XCTAssertFalse(isSubagentReport(["rootConversationId": "p1"]))
    XCTAssertFalse(isSubagentReport(["conversationId": "", "rootConversationId": "p1"]))
    XCTAssertFalse(isSubagentReport(["conversationId": "c1", "rootConversationId": ""]))
    XCTAssertFalse(isSubagentReport(["conversationId": 1, "rootConversationId": "p1"]))
    XCTAssertFalse(isSubagentReport(["conversationId": "c1", "rootConversationId": NSNull()]))
    XCTAssertFalse(isSubagentReport([:]))
    XCTAssertFalse(isSubagentReport(nil))
  }
}
