import Foundation
import OrbeTestSupport
import SQLite3
import XCTest

@testable import Orbe

/// ハーネス会話 DB ストア（`HarnessConversationStore` / `HarnessConversationDatabase` /
/// `HarnessConversationPersistence`）の永続往復・UPSERT 保護・閉鎖連動・入力履歴・
/// 3 段階破損境界・排他ロック・運転中破損遮断・保持上限回収を実オンディスク SQLite で守る。
///
/// 壊れると何が起きるか: 再起動後に過去会話や子セッション・履歴が消失または読込不能になる、
/// 1 件の会話やキャッシュ破損で健全な全会話が退避される、2 つ目の Orbe や運転中破損が原本 DB を
/// 破壊する、または閉鎖会話・入力履歴の保持上限と `ORBE_STATE_DIR` 隔離が崩れる。
@MainActor
final class HarnessConversationStoreTests: OrbeTestCase {
  nonisolated static let baseTime = Date(timeIntervalSince1970: 1_800_000_000)
  nonisolated static let defaultWorkspaceId = UUID(
    uuidString: "11111111-1111-4111-8111-111111111111"
  )!

  func openStore(
    folder: URL? = nil,
    retention: HarnessConversationPersistence.Retention = .default,
    pruneOnOpen: Bool = true,
    holding: Set<String> = [],
    onFault: ((String) -> Void)? = nil
  ) -> HarnessConversationStore {
    HarnessConversationStore.open(
      folder: folder,
      retention: retention,
      pruneOnOpen: pruneOnOpen,
      holding: holding,
      onFault: onFault
    )
  }

  func quarantinedNames(in folder: URL? = nil) throws -> [String] {
    let target = try folder ?? harnessConversationsFolder()
    let parent = target.deletingLastPathComponent()
    guard FileManager.default.fileExists(atPath: parent.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: parent.path)
      .filter { $0.hasPrefix("conversations-broken-") }
      .sorted()
  }

  func rawDatabase(in folder: URL? = nil) throws -> SQLiteDatabase {
    let target = try folder ?? harnessConversationsFolder()
    return try SQLiteDatabase(url: target.appendingPathComponent("db.sqlite"))
  }

  func makeRootItem(
    kind: HarnessAgentKind = .claude,
    model: String? = "fake-small",
    agentSessionId: String = "agent-s1",
    startSeq: Int = 0,
    entries: [HarnessEntry] = []
  ) -> HarnessConversationStore.SessionSyncItem {
    .init(
      id: "s1",
      seq: 1,
      kind: kind,
      parentId: nil,
      role: nil,
      roleSource: nil,
      model: model,
      agentSessionId: agentSessionId,
      startSeq: startSeq,
      newEntries: entries
    )
  }

  func makeChildItem(
    id: String = "s2",
    seq: Int = 2,
    kind: HarnessAgentKind = .codex,
    parentId: String = "s1",
    role: String = "worker",
    roleSource: HarnessRoleSource = .repository,
    model: String? = "fake-large",
    agentSessionId: String = "agent-s2",
    startSeq: Int = 0,
    entries: [HarnessEntry] = []
  ) -> HarnessConversationStore.SessionSyncItem {
    .init(
      id: id,
      seq: seq,
      kind: kind,
      parentId: parentId,
      role: role,
      roleSource: roleSource,
      model: model,
      agentSessionId: agentSessionId,
      startSeq: startSeq,
      newEntries: entries
    )
  }

  func seedConversation(
    in store: HarnessConversationStore,
    id: String = UUID().uuidString,
    cwd: String = "/repo/wt",
    workspaceId: UUID = defaultWorkspaceId,
    workspaceRootPath: String = "/repo",
    title: String = "初回会話",
    approvalPolicy: HarnessApprovalPolicy = .auto,
    origin: HarnessConversationOrigin = .manual,
    at time: Date = baseTime,
    entries: [HarnessEntry] = [.message(text: "hello")],
    children: [HarnessConversationStore.SessionSyncItem] = []
  ) -> String {
    let ok = store.syncConversation(
      .init(
        conversationId: id,
        cwd: cwd,
        workspaceId: workspaceId,
        workspaceRootPath: workspaceRootPath,
        title: title,
        createdAt: time,
        updatedAt: time,
        clearClosure: false,
        approvalPolicy: approvalPolicy,
        origin: origin,
        sessions: [makeRootItem(entries: entries)] + children
      )
    )
    XCTAssertTrue(ok, "会話シードの同期保存に失敗した")
    return id
  }

  // MARK: - 24 種エントリ往復・UPSERT・閉鎖連動・入力履歴

  /// 全 24 種 `HarnessEntry` が実 DB 往復で完全一致し、`entry_type` タグ一致・
  /// `delivered` の本文 `text` 除外・`undelivered` の本文 `text` 保持を満たす。
  func testAllEntryTypesRoundTripAndDeliveredOmitsPromptText() throws {
    let entries = Self.allTwentyFourEntries()
    XCTAssertEqual(Set(entries.map(\.entryType)).count, 24, "24 種すべてを網羅する")
    let id = UUID().uuidString
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: id, entries: entries)
      store.close()
    }

    do {
      let raw = try rawDatabase()
      let rows = try raw.select(
        "SELECT seq, entry_type, payload_json FROM entries WHERE conversation_id = ? ORDER BY seq ASC",
        [.text(id)]
      ) { (Int($0.int64(at: 0)), $0.text(at: 1) ?? "", $0.text(at: 2) ?? "") }
      XCTAssertEqual(rows.count, entries.count)
      for (index, entry) in entries.enumerated() {
        XCTAssertEqual(rows[index].0, index)
        XCTAssertEqual(rows[index].1, entry.entryType)
      }
      let deliveredJSON = try XCTUnwrap(rows.first { $0.1 == "delivered" }?.2)
      XCTAssertFalse(deliveredJSON.contains("secret-delivered-body"), "delivered に text を残さない")
      let undeliveredJSON = try XCTUnwrap(rows.first { $0.1 == "undelivered" }?.2)
      XCTAssertTrue(
        undeliveredJSON.contains("kept-undelivered-body"), "undelivered は text を保持する")
    }

    let reopened = openStore()
    defer { reopened.close() }
    let loaded = try reopened.loadConversation(id: id)
    XCTAssertEqual(loaded.sessions.first?.entries, entries)
  }

  /// 会話と親セッションの再同期（UPSERT）で子セッションと既存エントリが連鎖削除されず、
  /// 初期固定列（`cwd`・`workspaceRootPath`・`origin`・`createdAt`・子 `roleSource` 等）が保持される。
  func testUpsertPreservesChildrenEntriesAndImmutableColumns() throws {
    let t0 = Self.baseTime
    let t1 = t0.addingTimeInterval(30)
    let id = UUID().uuidString
    let store = openStore()
    defer { store.close() }

    _ = seedConversation(
      in: store, id: id, cwd: "/repo/a", workspaceRootPath: "/repo", title: "旧タイトル",
      origin: .job, at: t0, entries: [.message(text: "root-0")],
      children: [makeChildItem(entries: [.message(text: "child-0")])]
    )
    let updatedRoot = makeRootItem(
      model: "fake-large", agentSessionId: "agent-s1-v2", startSeq: 1,
      entries: [.message(text: "root-1")])
    let updatedChild = makeChildItem(
      kind: .agy, role: "tampered", roleSource: .user, model: "fake-small",
      agentSessionId: "agent-s2-v2", startSeq: 1, entries: [.message(text: "child-1")])
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id, cwd: "/other/cwd", workspaceId: UUID(),
          workspaceRootPath: "/other", title: "新タイトル",
          createdAt: t1, updatedAt: t1, clearClosure: false, sessions: [updatedRoot, updatedChild]
        )))

    let loaded = try store.loadConversation(id: id)
    XCTAssertEqual(loaded.title, "新タイトル")
    XCTAssertEqual(loaded.cwd, "/repo/a")
    XCTAssertEqual(loaded.workspaceId, Self.defaultWorkspaceId)
    XCTAssertEqual(loaded.workspaceRootPath, "/repo")
    XCTAssertEqual(loaded.origin, .job)
    XCTAssertEqual(loaded.createdAt, t0)
    XCTAssertEqual(loaded.updatedAt, t1)
    XCTAssertEqual(loaded.sessions.count, 2, "UPSERT で子セッションが CASCADE 消失しない")
    XCTAssertEqual(
      loaded.sessions[0].entries, [.message(text: "root-0"), .message(text: "root-1")])
    XCTAssertEqual(loaded.sessions[0].model, "fake-large")
    XCTAssertEqual(loaded.sessions[1].kind, .agy, "子の CLI 種別はセッション内ハンドオフで更新する")
    XCTAssertEqual(loaded.sessions[1].role, "worker")
    XCTAssertEqual(loaded.sessions[1].roleSource, .repository)
    XCTAssertEqual(
      loaded.sessions[1].entries,
      [.message(text: "child-0"), .message(text: "child-1")]
    )
  }

  /// 閉鎖 3 列の連動保存・タイトル無害化と空文字 `nil` 正規化・`workspaceRootPath` 絞り込み・
  /// `markOpened` / `clearClosure` による一括解除を満たす。
  func testClosureLifecycleAndSummaryFiltering() throws {
    let t0 = Self.baseTime
    let store = openStore()
    defer { store.close() }

    let idA = seedConversation(
      in: store, cwd: "/ws1/wt-a", workspaceRootPath: "/ws1", title: "A", at: t0)
    let idB = seedConversation(
      in: store, cwd: "/ws1/wt-b", workspaceRootPath: "/ws1", title: "B",
      at: t0.addingTimeInterval(10))
    let idC = seedConversation(
      in: store, cwd: "/ws2/main", workspaceRootPath: "/ws2", title: "C",
      at: t0.addingTimeInterval(20))

    XCTAssertFalse(
      store.markClosed(
        id: idA,
        closure: .init(closedAt: t0, origin: .gesture, title: "x"),
        workspaceRootPath: ""
      ),
      "空の workspaceRootPath は拒否する"
    )
    XCTAssertTrue(
      store.markClosed(
        id: idA,
        closure: .init(
          closedAt: t0.addingTimeInterval(5), origin: .gesture, title: " \u{202E}\n\t ")
      )
    )
    XCTAssertTrue(
      store.markClosed(
        id: idB,
        closure: .init(
          closedAt: t0.addingTimeInterval(15), origin: .controlAPI, title: "完了\u{202E}\n要約"),
        workspaceRootPath: "/ws1-moved"
      )
    )

    let closedAll = try store.listConversations(restorableOnly: true)
    XCTAssertEqual(closedAll.map(\.id), [idB, idA])
    XCTAssertNil(closedAll[1].closure?.title, "空白と制御文字のみのタイトルは nil に正規化する")
    XCTAssertEqual(closedAll[1].workspaceRootPath, "/ws1")
    XCTAssertEqual(closedAll[0].closure?.origin, .controlAPI)
    XCTAssertEqual(closedAll[0].closure?.title, "完了 要約")
    XCTAssertEqual(closedAll[0].workspaceRootPath, "/ws1-moved")

    XCTAssertEqual(
      try store.listConversations(workspaceRootPath: "/ws1", restorableOnly: false).map(\.id), [idA]
    )
    XCTAssertEqual(try store.listConversations(cwd: "/ws2/main").map(\.id), [idC])

    XCTAssertTrue(store.markOpened(id: idA))
    XCTAssertNil(try store.loadConversation(id: idA).closure)
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: idB, cwd: "/ws1/wt-b", workspaceId: Self.defaultWorkspaceId,
          workspaceRootPath: "/ws1-moved",
          title: "B", createdAt: t0, updatedAt: t0.addingTimeInterval(30),
          clearClosure: true, sessions: []
        )
      )
    )
    XCTAssertEqual(try store.listConversations(restorableOnly: true), [])
  }

  /// 入力履歴は `cwd` ごとに分離され、直前完全一致のみ除外しつつ上限超過分を古い順に剪定する。
  func testInputHistoryDeduplicatesConsecutiveAndPrunesPerCwd() throws {
    let store = openStore(retention: .init(maxClosedConversations: 10, maxInputHistoryPerCwd: 3))
    defer { store.close() }

    XCTAssertTrue(store.appendInputHistory(cwd: "/a", text: "one", at: Self.baseTime))
    XCTAssertFalse(store.appendInputHistory(cwd: "/a", text: "one", at: Self.baseTime))
    XCTAssertTrue(store.appendInputHistory(cwd: "/a", text: "two", at: Self.baseTime))
    XCTAssertTrue(store.appendInputHistory(cwd: "/a", text: "one", at: Self.baseTime))
    XCTAssertTrue(store.appendInputHistory(cwd: "/a", text: "three", at: Self.baseTime))
    XCTAssertTrue(store.appendInputHistory(cwd: "/b", text: "one", at: Self.baseTime))

    XCTAssertEqual(try store.loadInputHistory(cwd: "/a").map(\.text), ["three", "one", "two"])
    XCTAssertEqual(try store.loadInputHistory(cwd: "/a", limit: 2).map(\.text), ["three", "one"])
    XCTAssertEqual(try store.loadInputHistory(cwd: "/b").map(\.text), ["one"])
  }
}

extension HarnessConversationStoreTests {
  fileprivate static func allTwentyFourEntries() -> [HarnessEntry] {
    let diff = HarnessACPToolContent.diff(path: "a.swift", oldText: "old", newText: "new")
    let option = HarnessACPSelectOption(value: "fake-large", name: "Large")
    let question = HarnessUserQuestion(
      question: "続行しますか", header: "確認",
      options: [.init(label: "はい", description: "進める")], multiSelect: false
    )
    let delivered = HarnessDeliveredItem(
      from: .init(kind: .human, summary: "s", shown: "hi", text: "secret-delivered-body")
    )
    let undelivered = HarnessDelivery(
      kind: .childDone, summary: "done", shown: "ok", text: "kept-undelivered-body"
    )
    return [
      .message(text: "本文"),
      .thought(text: "思考"),
      .tool(
        .init(
          id: "t1", title: "run", kind: "execute", status: .completed, content: [.text("x")],
          output: "out")),
      .toolContent(id: "t1", title: "run", content: [diff]),
      .connected(
        .init(
          resumed: true, agent: "fake", version: "0.1", role: "worker", roleSource: .repository,
          systemPromptDelivery: .antigravityMeta, tools: ["Skill", "Agent"], model: "fake-small"
        )),
      .released(exited: true),
      .delivered(items: [delivered]),
      .undelivered(items: [undelivered]),
      .skillAccepted(skill: "review", args: "--fast"),
      .agentStarted(
        .init(
          child: "s2", childKind: .codex, role: "worker", roleSource: .user,
          skill: "review", group: "g1", model: "fake-large", assigned: true
        )),
      .agentResumed(child: "s2", childKind: .codex, group: "g1"),
      .askParentAccepted(question: "方針は？"),
      .askUserAccepted(question: "q1", questions: [question]),
      .userAnswered(question: "q1", answers: ["はい"]),
      .toolRejected(tool: "Agent", error: "不可", reason: .skillUnavailable),
      .autoApproved(title: "Skill"),
      .groupHeld(group: "g1", waitingFor: .turnEnd),
      .groupHeld(group: "g1", waitingFor: .sessions(["s2", "s3"])),
      .groupDelivered(group: "g1", children: ["s2", "s3"]),
      .model(
        .init(
          result: .switched, requested: "fake-large", current: "fake-large", options: [option],
          error: nil)),
      .model(
        .init(
          result: .fallback, requested: "retired", current: "fake-large", options: [option],
          error: "fallback")),
      .deadlock(waitingChildren: ["s2", "s3"]),
      .outcome(
        .completed(waits: [.child("s2"), .parent, .user("q1")], reportedTo: "s1", held: false)),
      .outcome(.cancelled(cause: .interrupt)),
      .outcome(.failed(reason: "err", waits: [.child("s2")])),
      .cancelled(cause: .exit, waits: [.user("q1")]),
    ] + approvalPolicyEntries() + [parentHandoffEntry()]
  }

  fileprivate static func approvalPolicyEntries() -> [HarnessEntry] {
    [
      .approvalPolicy(
        .init(
          result: .switched, policy: .never, requestedMode: "bypassPermissions",
          appliedMode: "bypassPermissions", error: nil)),
      .approvalPolicy(
        .init(
          result: .fallback, policy: .auto, requestedMode: "auto", appliedMode: "acceptEdits",
          error: "fallback")),
      .approvalPolicy(
        .init(
          result: .rejected, policy: .ask, requestedMode: "default", appliedMode: nil,
          error: "rejected")),
    ]
  }
}
