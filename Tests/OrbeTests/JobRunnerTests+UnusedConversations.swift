import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 履歴のどの試行も使っていない、ジョブの会話の整理。
extension JobRunnerTests {
  private typealias Support = HarnessEngineTestSupport

  private func saveConversation(
    _ origin: HarnessConversationOrigin, createdAt: Date = Date(timeIntervalSinceNow: 60)
  ) -> UUID {
    let id = UUID()
    let session = HarnessConversationStore.SessionSyncItem(
      id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil, model: nil,
      agentSessionId: "agent", startSeq: 0, newEntries: [.message(text: "x")])
    XCTAssertTrue(
      harness.conversationStore.syncConversation(
        .init(
          conversationId: id.uuidString, cwd: "/repo", workspaceId: Self.workspace,
          workspaceRootPath: "/repo", title: "x", createdAt: createdAt, updatedAt: createdAt,
          clearClosure: false, origin: origin, sessions: [session])))
    return id
  }

  private func isSaved(_ conversation: UUID) -> Bool {
    (try? harness.conversationStore.loadConversation(id: conversation.uuidString)) != nil
  }

  /// 消えるのは、履歴から実行が消えて、どの試行も使わなくなったジョブの会話だけ。
  func testOnlyJobConversationsWithoutHistoryAreDeleted() throws {
    try Support.stageBundledOrbeMcp()
    var tabs: Set<UUID> = []
    harness.conversationsInTabs = { tabs }
    openRunner()
    try register("done", steps: [Self.agent("a", "!say 1")])
    try register("open", steps: [Self.agent("a", "!hang")])
    let used = try XCTUnwrap(ended(start("done")).result("a")?.conversation)
    let running = try start("open")
    let open = try XCTUnwrap(UUID(uuidString: conversation().conversationId))
    pumpMain(until: { isSaved(open) }, "前提: 動いている会話が保存されている")
    let (manual, inTab, unused) = (
      saveConversation(.manual), saveConversation(.job), saveConversation(.job)
    )
    tabs = [inTab]
    try execute("UPDATE step_attempts SET conversation_id = NULL WHERE run_id = '\(running)'")

    runner.deleteUnusedConversations()

    XCTAssertEqual(
      [used, open, manual, inTab, unused].map(isSaved), [true, true, true, true, false])
    try harness.conversationStore.deleteJobConversations([manual])
    XCTAssertTrue(isSaved(manual), "ジョブの会話だけを消す")

    XCTAssertTrue(try runner.delete(JobStoreTests.key("done")))
    pumpMain(until: { !isSaved(used) }, "履歴から消えた実行の会話が残っている")
  }

  /// 始まらなかった実行が続いても、動いた実行の会話は残る。動いた実行が履歴から押し出されると消える。
  func testAConversationLastsAsLongAsItsRunStaysInTheHistory() throws {
    try Support.stageBundledOrbeMcp()
    harness.conversationsInTabs = { [] }
    openRunner()
    try register("job", steps: [Self.agent("a", "!say 1")])
    let ran = try ended(start("job"))
    let used = try XCTUnwrap(ran.result("a")?.conversation)
    func saveEndedRuns(_ stage: JobRun.Stage) throws {
      let runs = try (0..<100).map { _ in
        var run = JobRun(
          id: UUID(), workspace: Self.workspace, definition: ran.definition,
          inputs: JobValues(triggerKind: .manual), stage: stage)
        try run.cancel()
        return run
      }
      try runner.store.save(
        JobStateChanges(runs: runs), now: Date(timeIntervalSinceNow: 30 * 24 * 60 * 60))
    }

    try saveEndedRuns(.waiting(since: nil))
    runner.deleteUnusedConversations()
    XCTAssertTrue(isSaved(used), "始まらなかった実行が、動いた実行の会話を押し出している")

    try saveEndedRuns(.begun)
    pumpMain(until: { !isSaved(used) }, "履歴から消えた実行の会話が残っている")
  }

  /// 使っている会話の一覧か、タブの会話が分からないうちは、1 件も消さない。
  func testNothingIsDeletedWhileTheReferencesAreUnknown() throws {
    try Support.stageBundledOrbeMcp()
    let unused = saveConversation(.job)
    openRunner()
    try register("job", steps: [Self.agent("a", "!say 1")])
    let used = try XCTUnwrap(ended(start("job")).result("a")?.conversation)
    func assertKept(_ reason: String, line: UInt = #line) {
      runner.deleteUnusedConversations()
      XCTAssertEqual([used, unused].map(isSaved), [true, true], reason, line: line)
    }
    assertKept("タブの会話が分からない")

    harness.conversationsInTabs = { [] }
    try execute("UPDATE step_attempts SET conversation_id = 'x'")
    assertKept("読めない ID がある")
    try execute("UPDATE step_attempts SET conversation_id = '\(used)'")

    try register("shell", steps: [Self.shell("a", "true")])
    _ = try start("shell")
    try blockSaving()
    pumpMain(until: { runner.isUnsaved }, "前提: 保存できていない")
    assertKept("保存できていない変化がある")
    try unblockSaving()
    runner.close()
    assertKept("閉じた")

    launchRunner(now: { Date() })
    assertKept("開いている途中")
    pumpMain(until: { runner.phase == .ready }, "開かない")
    XCTAssertEqual([used, unused].map(isSaved), [true, false], "起動時の回収の後に整理する")
  }

  /// ジョブ DB を作り直すと、それまでの会話を使った実行が分からなくなる。作り直した起動でも、その後の起動でも残す。
  func testConversationsOlderThanTheHistoryAreKept() throws {
    harness.conversationsInTabs = { [] }
    let start = Date()
    let old = saveConversation(.job, createdAt: start)
    openRunner { start + 60 }
    let new = saveConversation(.job, createdAt: start + 120)
    runner.close()

    openRunner { start + 180 }

    XCTAssertEqual([old, new].map(isSaved), [true, false])
  }
}
