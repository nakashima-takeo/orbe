import Foundation
import OrbeTestSupport
import SQLite3
import XCTest

@testable import Orbe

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
      agent: nil,
      agentSource: nil,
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
    agent: String = "worker",
    agentSource: HarnessExtensionSource = .repository,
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
      agent: agent,
      agentSource: agentSource,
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
      kind: .agy, agent: "tampered", agentSource: .user, model: "fake-small",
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
    XCTAssertEqual(loaded.sessions[1].agent, "worker")
    XCTAssertEqual(loaded.sessions[1].agentSource, .repository)
    XCTAssertEqual(
      loaded.sessions[1].entries,
      [.message(text: "child-0"), .message(text: "child-1")]
    )
  }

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
