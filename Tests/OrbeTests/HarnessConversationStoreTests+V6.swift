import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 会話 DB v6 の契約（v5 からの無損失な移行、ジョブの会話・親の役割・自動引き継ぎの抑止の保存、ジョブの会話を
/// 復元の一覧と保持上限から外すこと）を守る。
///
/// 壊れると何が起きるか: Orbe の更新で利用者の会話履歴・Stash・入力履歴が失われる、ジョブの会話を記録した後の起動で
/// 会話 DB が退避される、ジョブの会話が ⇧⌘T に並び、利用者の会話を保持上限から押し出す。
extension HarnessConversationStoreTests {
  /// v5 の会話 DB を開くと退避せずに移行し、会話・子の会話・やり取り・閉鎖の記録・Stash・入力履歴・モデル候補が
  /// 移行の前と一致する。既存の会話はすべて利用者の会話として残る。
  func testV5MigrationKeepsEveryRecordAsManual() throws {
    let before: StoredContents
    do {
      let store = openStore()
      let ids = seedEveryKindOfRecord(in: store)
      before = try StoredContents(of: store, ids: ids)
      store.close()
    }
    XCTAssertEqual(before.conversations.map(\.origin), [.manual, .manual, .manual])
    try replaceWithV5Database()

    let migrated = openStore()
    defer { migrated.close() }
    XCTAssertEqual(try quarantinedNames(), [], "v5 からの移行で退避が発生しない")
    XCTAssertEqual(
      try StoredContents(of: migrated, ids: before.conversations.map(\.id)), before)
  }

  /// 移行した DB に、親が役割と自動引き継ぎの抑止を持つジョブの会話を保存でき、次の起動でも退避されずに読める。
  func testMigratedDatabaseStoresJobConversationWithRoleAndPinnedRoot() throws {
    let id = UUID().uuidString
    openStore().close()
    try replaceWithV5Database()
    do {
      let store = openStore()
      let root = HarnessConversationStore.SessionSyncItem(
        id: "s1", seq: 1, kind: .codex, parentId: nil, role: "worker", roleSource: .repository,
        model: "fake-large", agentSessionId: "agent-s1", autoFallbackDisabled: true, startSeq: 0,
        newEntries: [.message(text: "hello")])
      XCTAssertTrue(
        store.syncConversation(
          .init(
            conversationId: id, cwd: "/repo/wt", workspaceId: Self.defaultWorkspaceId,
            workspaceRootPath: "/repo", title: "ジョブの会話", createdAt: Self.baseTime,
            updatedAt: Self.baseTime, clearClosure: false, origin: .job, sessions: [root])))
      store.close()
    }

    let reopened = openStore()
    defer { reopened.close() }
    XCTAssertEqual(try quarantinedNames(), [], "ジョブの会話を持つ DB を起動時の検査で退避しない")
    let saved = try reopened.loadConversation(id: id)
    XCTAssertEqual(saved.origin, .job)
    let root = try XCTUnwrap(saved.sessions.first)
    XCTAssertEqual(root.role, "worker")
    XCTAssertEqual(root.roleSource, .repository)
    XCTAssertTrue(root.autoFallbackDisabled)
  }

  /// 閉じたジョブの会話は、復元の一覧に出ず、利用者の会話の保持上限の件数にも数えない。回収の対象にもならない。
  func testJobConversationsStayOutOfRestorableListAndRetention() throws {
    let store = openStore()
    defer { store.close() }
    func seedClosed(_ origin: HarnessConversationOrigin, at offset: TimeInterval) -> String {
      let id = seedConversation(in: store, origin: origin)
      store.markClosed(
        id: id, closure: .init(closedAt: Self.baseTime.addingTimeInterval(offset), origin: .agent))
      return id
    }
    let manual = (0..<3).map { seedClosed(.manual, at: TimeInterval($0)) }
    let jobs = (10..<13).map { seedClosed(.job, at: TimeInterval($0)) }

    XCTAssertEqual(store.pruneClosedConversations(limit: 2), 1)

    XCTAssertEqual(
      try store.listConversations(restorableOnly: true).map(\.id), [manual[2], manual[1]])
    XCTAssertEqual(
      Set(try store.listConversations().map(\.id)), Set([manual[1], manual[2]] + jobs))
  }

  /// 開いた会話（役割ありの子と、自動引き継ぎを抑止した孫を持つ）・閉じた会話 2 件・Stash・入力履歴・モデル候補を保存し、
  /// 会話の ID を返す。
  private func seedEveryKindOfRecord(in store: HarnessConversationStore) -> [String] {
    let open = seedConversation(
      in: store, cwd: "/repo/open", title: "開いた会話", approvalPolicy: .ask,
      entries: [.message(text: "親の 1 件目"), .thought(text: "親の 2 件目")],
      children: [
        makeChildItem(entries: [.message(text: "子の 1 件目")]),
        .init(
          id: "s3", seq: 3, kind: .agy, parentId: "s2", role: nil, roleSource: nil, model: nil,
          agentSessionId: "agent-s3", autoFallbackDisabled: true, startSeq: 0,
          newEntries: [.message(text: "孫の 1 件目"), .message(text: "孫の 2 件目")]),
      ])
    let titled = seedConversation(
      in: store, workspaceId: UUID(), workspaceRootPath: "/other", title: "閉じた会話",
      approvalPolicy: .never, at: Self.baseTime.addingTimeInterval(1))
    let untitled = seedConversation(
      in: store, at: Self.baseTime.addingTimeInterval(2), children: [makeChildItem()])
    store.markClosed(
      id: titled,
      closure: .init(
        closedAt: Self.baseTime.addingTimeInterval(10), origin: .gesture, title: "閉じた時の題名"))
    store.markClosed(
      id: untitled,
      closure: .init(closedAt: Self.baseTime.addingTimeInterval(20), origin: .process))
    store.saveStash(
      [HarnessStashItem(seq: 2, text: "Stash 2"), HarnessStashItem(seq: 1, text: "Stash 1")],
      conversationId: open)
    store.saveStash([HarnessStashItem(seq: 1, text: "閉じた会話の Stash")], conversationId: titled)
    for (cwd, text) in [("/repo/open", "入力 1"), ("/other", "入力 2"), ("/repo/open", "入力 3")] {
      store.appendInputHistory(cwd: cwd, text: text, at: Self.baseTime)
    }
    for kind in [HarnessAgentKind.claude, .codex] {
      store.updateModelCache(
        kind: kind,
        choice: HarnessModelChoice(
          configId: "model", currentValue: "\(kind.rawValue)-1",
          options: [.init(value: "\(kind.rawValue)-1", name: "モデル 1")]),
        at: Self.baseTime)
    }
    return [open, titled, untitled]
  }
}

/// 会話 DB から読める利用者の記録の全体。
@MainActor
private struct StoredContents: Equatable {
  let conversations: [HarnessSavedConversation]
  let restorable: [HarnessConversationSummary]
  let stashes: [[HarnessStashItem]]
  let inputHistory: [HarnessInputHistoryItem]
  let modelCaches: [HarnessAgentKind: HarnessModelCacheRecord]

  init(of store: HarnessConversationStore, ids: [String]) throws {
    conversations = try ids.map { try store.loadConversation(id: $0) }
    restorable = try store.listConversations(restorableOnly: true)
    stashes = try ids.map { try store.loadStash(conversationId: $0) }
    inputHistory = try ["/repo/open", "/other"].flatMap { try store.loadInputHistory(cwd: $0) }
    modelCaches = store.modelCaches
  }
}
