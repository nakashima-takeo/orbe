import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 待ちの条件の制御 API 側（`set_wait_condition` が呼び出し元タブから作業ディレクトリと会話を入れる・一覧の形）と、
/// 付けた条件を窓が裏で確かめること。
///
/// 壊れると何が起きるか: 人がシェルから付けた条件が、たまたまそのタブにいた agent の会話のものとして残り、⌘↵ が別の
/// 会話を再開する。条件と経過が一覧に出ず、AI が同じ条件で付け直せない。付けた条件が一度も確かめられず、いつまでも
/// 解けない。
extension WindowControllerTaskControlTests {
  private func condition(deadlineIn: TimeInterval = 3600) -> WaitConditionRequest {
    WaitConditionRequest(
      description: "レビューが付いたら", command: "exit 1", everyMinutes: 10,
      deadline: Date().addingTimeInterval(deadlineIn))
  }

  private func addWaiting(
    _ wc: WindowController, callerTabId: Int?, command: String = "exit 1"
  ) throws -> Int {
    var draft = TaskDraft(title: "設定の検索を速くする")
    draft.waitingReason = "レビュー待ち"
    let added = try success(
      wc.controlAddTask(draft, workspaceId: nil, callerTabId: callerTabId))
    let id = try XCTUnwrap((added["task"] as? [String: Any])?["taskId"] as? Int)
    var request = condition()
    request.command = command
    _ = try success(wc.controlSetWaitCondition(taskId: id, .set(request), callerTabId: callerTabId))
    return id
  }

  private func listedCondition(_ wc: WindowController) throws -> [String: Any] {
    let waiting = try XCTUnwrap(try listed(wc).first?["waiting"] as? [String: Any])
    return try XCTUnwrap(waiting["condition"] as? [String: Any])
  }

  private func report(_ wc: WindowController, _ tab: WorkspaceTab, _ agent: String, _ state: String)
  {
    wc.controlReportAgent(
      tab: tab,
      report: AgentHookReport(
        agent: agent, state: state, sessionId: "s-1", reporterGroup: foregroundReporter(tab)))
  }

  // MARK: - 付ける

  func testConditionFromAWorkingAgentRecordsItsConversationAndDirectory() throws {
    let wc = try launch()
    let tab = try backgroundTab(wc)
    report(wc, tab, "claude", "working")

    _ = try addWaiting(wc, callerTabId: tab.id)

    let listed = try listedCondition(wc)
    XCTAssertEqual(listed["description"] as? String, "レビューが付いたら")
    XCTAssertEqual(listed["command"] as? String, "exit 1")
    XCTAssertEqual(listed["everyMinutes"] as? Int, 10)
    XCTAssertEqual(listed["directory"] as? String, tab.cwd, "呼び出し元タブの作業ディレクトリで走る")
    XCTAssertEqual(
      listed["agent"] as? [String: String], ["command": "claude", "sessionId": "s-1"])
    XCTAssertEqual(listed["checks"] as? Int, 0)
  }

  /// 会話を残すのは、呼び出し元タブの agent が作業中を報告しているときだけ。
  func testConditionFromATabWhoseAgentIsNotWorkingRecordsNoConversation() throws {
    let wc = try launch()
    let tab = try backgroundTab(wc)
    report(wc, tab, "codex", "idle")

    _ = try addWaiting(wc, callerTabId: tab.id)

    let listed = try listedCondition(wc)
    XCTAssertNil(listed["agent"])
    XCTAssertEqual(listed["directory"] as? String, tab.cwd)
  }

  func testSetWaitConditionRejectsConditionsTheStoreRefusesAndClears() throws {
    let wc = try launch()
    let tab = try backgroundTab(wc)
    report(wc, tab, "claude", "working")
    let id = try XCTUnwrap(try added(wc)["taskId"] as? Int)

    XCTAssertEqual(
      code(wc.controlSetWaitCondition(taskId: id, .set(condition()), callerTabId: tab.id)),
      -32602, "待っていないタスクには付けられない")

    _ = try success(
      wc.controlUpdateTask(
        taskId: id, TaskUpdate(waitingReason: .set("返事")), workspaceId: nil))
    XCTAssertEqual(
      code(
        wc.controlSetWaitCondition(
          taskId: id, .set(condition(deadlineIn: -60)), callerTabId: tab.id)), -32602,
      "過ぎた期限は付けられない")

    _ = try success(
      wc.controlSetWaitCondition(taskId: id, .set(condition()), callerTabId: tab.id))
    XCTAssertEqual(
      try listedCondition(wc)["agent"] as? [String: String],
      ["command": "claude", "sessionId": "s-1"])

    _ = try success(wc.controlSetWaitCondition(taskId: id, .clear, callerTabId: tab.id))
    let waiting = try XCTUnwrap(try listed(wc).first?["waiting"] as? [String: Any])
    XCTAssertNil(waiting["condition"], "条件だけを外す")
    XCTAssertEqual(waiting["reason"] as? String, "返事", "待ちは残る")
  }

  // MARK: - 確かめる

  func testWindowChecksTheConditionInTheBackgroundAndResolvesTheWait() throws {
    let wc = try launch()
    _ = try addWaiting(wc, callerTabId: nil, command: "echo レビューが付いた")

    XCTAssertTrue(
      waitUntil { wc.taskStore.tasks.first?.waitResolution != nil }, "付けた直後に確かめて解ける")
    XCTAssertEqual(wc.taskStore.tasks.first?.waitResolution?.headline, "レビューが付いた")
    XCTAssertEqual(
      wc.attentionStore.transient?.taskNotice?.taskId, wc.taskStore.tasks.first?.id,
      "解けたことは係から窓の知らせ（ピルと音）まで届く")
  }

  func testResolvedWaitIsListedWithItsConditionInsteadOfTheWait() throws {
    let wc = try launch()
    let id = try addWaiting(wc, callerTabId: nil)
    let conditionId = try XCTUnwrap(wc.taskStore.tasks.first?.waiting?.condition?.id)
    let now = Date()
    wc.taskStore.recordCheck(
      id, condition: conditionId,
      BackgroundRunResult(
        commandLine: "exit 1", startedAt: now, endedAt: now, ending: .exited(0),
        output: .command(stdout: .init(data: Data("レビューが付いた\n".utf8)), stderr: .init())))

    let task = try XCTUnwrap(try listed(wc).first)
    XCTAssertNil(task["waiting"])
    let resolved = try XCTUnwrap(task["waitResolved"] as? [String: Any])
    XCTAssertEqual(resolved["how"] as? String, "satisfied")
    XCTAssertEqual(resolved["output"] as? String, "レビューが付いた\n")
    let waiting = try XCTUnwrap(resolved["waiting"] as? [String: Any])
    XCTAssertEqual(waiting["reason"] as? String, "レビュー待ち")
    let condition = try XCTUnwrap(waiting["condition"] as? [String: Any])
    XCTAssertEqual(condition["checks"] as? Int, 1)
    XCTAssertEqual((condition["lastCheck"] as? [String: Any])?["result"] as? String, "success")
  }

  /// 最後の確認は、結果の名前に加えて中身（終了コード・シグナル・上限の種類・始められなかった理由）を出す——条件を
  /// 書いた AI が「まだ」と「壊れている」を見分け、始められない条件を付け直せるように。
  func testLastCheckCarriesWhatTheResultHolds() throws {
    let wc = try launch()
    let id = try addWaiting(wc, callerTabId: nil)
    let conditionId = try XCTUnwrap(wc.taskStore.tasks.first?.waiting?.condition?.id)
    let now = Date()
    func record(_ ending: BackgroundEnding) throws -> [String: Any] {
      wc.taskStore.recordCheck(
        id, condition: conditionId,
        BackgroundRunResult(
          commandLine: "exit 1", startedAt: now, endedAt: now, ending: ending,
          output: .command(stdout: .init(), stderr: .init())))
      return try XCTUnwrap(try listedCondition(wc)["lastCheck"] as? [String: Any])
    }

    XCTAssertEqual(try record(.exited(2))["code"] as? Int32, 2)
    XCTAssertEqual(try record(.signaled(15))["signal"] as? Int32, 15)
    XCTAssertEqual(try record(.limited(.idle))["limit"] as? String, "idle")
    XCTAssertEqual(
      try record(.notStarted(.directoryMissing("/gone")))["reason"] as? String,
      "directory missing: /gone")
  }
}
