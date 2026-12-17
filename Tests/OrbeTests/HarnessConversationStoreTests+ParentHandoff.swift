import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 親ハンドオフに伴う会話 DB の契約（v2→v3 の無損失移行・`s1` に限る `kind` 更新・境界ログの復号検証）を守る。
///
/// 壊れると何が起きるか: 既存会話 DB が退避されて履歴を失う、子の CLI 種別が親の切替で書き換わって再開先を誤る、
/// 改ざんされた境界ログがそのまま復元される。
extension HarnessConversationStoreTests {
  /// v2 の会話 DB を開くと退避せず v3 へ移行し、既存の会話・セッション・エントリをそのまま復元する。
  func testV2ToV3MigrationPreservesDataAndBumpsUserVersion() throws {
    let id = UUID().uuidString
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: id, title: "v2既存会話", children: [makeChildItem()])
      store.close()
    }
    try rawDatabase().exec("PRAGMA user_version = 2;")

    do {
      let store = openStore()
      defer { store.close() }
      XCTAssertEqual(try quarantinedNames(), [], "v2→v3 移行で退避が発生しない")
      let loaded = try store.loadConversation(id: id)
      XCTAssertEqual(loaded.title, "v2既存会話")
      XCTAssertEqual(loaded.sessions.map(\.kind), [.claude, .codex])
      XCTAssertEqual(loaded.sessions.first?.entries, [.message(text: "hello")])
    }
    let version = try rawDatabase().select("PRAGMA user_version;", []) { $0.int64(at: 0) }
    XCTAssertEqual(version, [3])
  }

  /// 再同期の UPSERT は `s1` の `kind` だけを更新し、子の `kind` は作成時の値を保つ。閉じた会話一覧も新しい親の CLI を示す。
  func testUpsertUpdatesKindOnlyForRootSession() throws {
    let store = openStore()
    defer { store.close() }
    let id = seedConversation(in: store, children: [makeChildItem(kind: .claude)])
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id, cwd: "/repo/wt", workspaceId: Self.defaultWorkspaceId,
          workspaceRootPath: "/repo", title: "初回会話", createdAt: Self.baseTime,
          updatedAt: Self.baseTime.addingTimeInterval(10), clearClosure: false,
          sessions: [
            makeRootItem(
              kind: .codex, model: "fake-large", agentSessionId: "agent-codex", startSeq: 1,
              entries: [Self.parentHandoffEntry()]),
            makeChildItem(kind: .agy, startSeq: 0),
          ])))

    let loaded = try store.loadConversation(id: id)
    XCTAssertEqual(loaded.sessions.map(\.kind), [.codex, .claude])
    XCTAssertEqual(loaded.sessions.first?.model, "fake-large")
    XCTAssertEqual(loaded.sessions.first?.agentSessionId, "agent-codex")
    XCTAssertEqual(
      loaded.sessions.first?.entries, [.message(text: "hello"), Self.parentHandoffEntry()])
    XCTAssertEqual(try store.listConversations().first?.rootKind, .codex)
  }

  /// 件数の整合しない境界ログはその会話の読込だけを破損として拒否し、他の会話とストアは影響を受けない。
  func testInconsistentParentHandoffPayloadCorruptsOnlyThatConversation() throws {
    let goodId = UUID().uuidString
    let badId = UUID().uuidString
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: goodId, entries: [Self.parentHandoffEntry()])
      _ = seedConversation(in: store, id: badId, entries: [Self.parentHandoffEntry()])
      store.close()
    }
    try rawDatabase().run(
      """
      UPDATE entries SET payload_json = json_set(payload_json, '$.totalChangedFileCount', 1)
      WHERE conversation_id = ?;
      """,
      [.text(badId)])

    let store = openStore()
    defer { store.close() }
    XCTAssertEqual(try quarantinedNames(), [], "個別会話の破損はフォルダ退避しない")
    XCTAssertEqual(
      try store.loadConversation(id: goodId).sessions.first?.entries, [Self.parentHandoffEntry()])
    XCTAssertThrowsError(try store.loadConversation(id: badId)) { error in
      XCTAssertEqual(error as? HarnessStoreError, .corruptConversation(badId))
    }
    XCTAssertTrue(store.isAvailable)
  }

  static func parentHandoffEntry() -> HarnessEntry {
    .parentHandoff(
      .init(
        fromKind: .claude, fromModel: "fake-small", toKind: .codex, toModel: nil,
        recentTurnCount: 6,
        changedFiles: [
          .init(path: "a.swift", addedLines: 3, removedLines: 1),
          .init(path: "b.swift", addedLines: nil, removedLines: nil),
        ],
        totalChangedFileCount: 40,
        resumableChildren: [.init(id: "s2", role: "worker", kind: .agy, model: nil)],
        totalResumableChildCount: 17))
  }
}
