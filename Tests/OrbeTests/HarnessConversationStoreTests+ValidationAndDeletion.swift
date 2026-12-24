import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 会話 DB の `workspace_id` 絞り込み・`onlyIfOpen` 閉鎖・書込時構造検証・
/// `loadConversation` Tier 1 破損境界・モデルキャッシュロールバック・削除 API を守る。
extension HarnessConversationStoreTests {
  /// `markClosed` の `matchingWorkspaceId` は SQL 側で `workspace_id` 一致時のみ `workspace_root_path` を更新し、
  /// 不一致時は既存値を保持しつつ閉鎖を記録し、空パス拒否と `onlyIfOpen` 保護を維持する。
  func testMarkClosedUpdatesWorkspaceRootPathOnlyWhenMatchingWorkspaceIdMatches() throws {
    let ws1 = Self.defaultWorkspaceId
    let ws2 = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
    let t0 = Self.baseTime
    let store = openStore()
    defer { store.close() }

    let idMatch = seedConversation(
      in: store, cwd: "/ws1/a", workspaceId: ws1, workspaceRootPath: "/ws1", title: "M", at: t0)
    let idMismatch = seedConversation(
      in: store, cwd: "/ws1/b", workspaceId: ws1, workspaceRootPath: "/ws1", title: "X", at: t0)

    let close1 = HarnessConversationClosure(closedAt: t0.addingTimeInterval(10), origin: .gesture)
    let close2 = HarnessConversationClosure(
      closedAt: t0.addingTimeInterval(20), origin: .controlAPI)

    XCTAssertFalse(
      store.markClosed(
        id: idMatch, closure: close1, workspaceRootPath: "", matchingWorkspaceId: ws1),
      "matchingWorkspaceId 指定時も空の workspaceRootPath は拒否する")
    XCTAssertNil(try store.loadConversation(id: idMatch).closure)

    XCTAssertTrue(
      store.markClosed(
        id: idMatch, closure: close1, workspaceRootPath: "/ws1-new", matchingWorkspaceId: ws1,
        onlyIfOpen: true))
    XCTAssertTrue(
      store.markClosed(
        id: idMatch, closure: close2, workspaceRootPath: "/ws1-later", matchingWorkspaceId: ws1,
        onlyIfOpen: true))
    XCTAssertTrue(
      store.markClosed(
        id: idMismatch, closure: close1, workspaceRootPath: "/ws2-new", matchingWorkspaceId: ws2,
        onlyIfOpen: true))

    let loadedMatch = try store.loadConversation(id: idMatch)
    XCTAssertEqual(loadedMatch.workspaceRootPath, "/ws1-new", "一致時は更新し onlyIfOpen で再上書きしない")
    XCTAssertEqual(loadedMatch.closure, close1)

    let loadedMismatch = try store.loadConversation(id: idMismatch)
    XCTAssertEqual(loadedMismatch.workspaceRootPath, "/ws1", "不一致時は既存値を保持する")
    XCTAssertEqual(loadedMismatch.closure, close1, "不一致時も閉鎖記録は書き込む")
  }

  /// `workspace_id` は `markClosed` でも不変で、`listConversations(workspaceId:)` で同一パス別
  /// workspace を分離でき、`onlyIfOpen: true` は既閉鎖行を上書きしない。`syncConversation` は
  /// 小文字 UUID を大文字へ正規化し、入力履歴上限 0 は該当 `cwd` の既存行だけを削除する。
  func testWorkspaceIdFilteringOnlyIfOpenClosureAndZeroLimitInputHistory() throws {
    let ws1 = Self.defaultWorkspaceId
    let ws2 = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
    let t0 = Self.baseTime
    let store = openStore()
    defer { store.close() }

    let rawLowerId = UUID().uuidString.lowercased()
    let id1 = rawLowerId.uppercased()
    _ = seedConversation(
      in: store, id: rawLowerId, cwd: "/shared/wt", workspaceId: ws1,
      workspaceRootPath: "/shared", title: "WS1-A", at: t0)
    let id2 = seedConversation(
      in: store, cwd: "/shared/wt", workspaceId: ws1,
      workspaceRootPath: "/shared", title: "WS1-B", at: t0.addingTimeInterval(5))
    let id3 = seedConversation(
      in: store, cwd: "/shared/wt", workspaceId: ws2,
      workspaceRootPath: "/shared", title: "WS2-A", at: t0.addingTimeInterval(10))

    let firstClose = HarnessConversationClosure(
      closedAt: t0.addingTimeInterval(20), origin: .gesture, title: "初回閉鎖")
    let secondClose = HarnessConversationClosure(
      closedAt: t0.addingTimeInterval(40), origin: .controlAPI, title: "上書き禁止")
    XCTAssertTrue(
      store.markClosed(
        id: id1, closure: firstClose, workspaceRootPath: "/shared-moved", onlyIfOpen: true))
    XCTAssertTrue(
      store.markClosed(
        id: id1, closure: secondClose, workspaceRootPath: "/other", onlyIfOpen: true))

    let loaded1 = try store.loadConversation(id: id1)
    XCTAssertEqual(loaded1.id, id1, "小文字 UUID は大文字に正規化されて保存される")
    XCTAssertEqual(loaded1.workspaceId, ws1, "markClosed で workspaceId は変わらない")
    XCTAssertEqual(loaded1.workspaceRootPath, "/shared-moved")
    XCTAssertEqual(loaded1.closure, firstClose, "onlyIfOpen: true は既閉鎖行を上書きしない")

    XCTAssertEqual(
      Set(try store.listConversations(workspaceId: ws1).map(\.id)), [id1, id2])
    XCTAssertEqual(
      try store.listConversations(workspaceId: ws1, restorableOnly: true).map(\.id), [id1])
    XCTAssertEqual(
      try store.listConversations(workspaceId: ws2, workspaceRootPath: "/shared").map(\.id), [id3])

    XCTAssertTrue(store.appendInputHistory(cwd: "/a", text: "old-a", at: t0))
    XCTAssertTrue(store.appendInputHistory(cwd: "/b", text: "keep-b", at: t0))
    store.close()

    let zeroStore = openStore(
      retention: .init(maxClosedConversations: 10, maxInputHistoryPerCwd: 0))
    defer { zeroStore.close() }
    XCTAssertFalse(zeroStore.appendInputHistory(cwd: "/a", text: "new-a", at: t0))
    XCTAssertEqual(try zeroStore.loadInputHistory(cwd: "/a"), [])
    XCTAssertEqual(try zeroStore.loadInputHistory(cwd: "/b").map(\.text), ["keep-b"])
  }

  /// `syncConversation` は構造不変条件違反と DB 制約違反を `onFault` 非発火でロールバック拒否し、
  /// 親より子先頭で渡された正常バッチは `seq` 昇順に整列して保存する。
  func testSyncConversationValidatesStructureRollsBackAndKeepsStoreOpen() throws {
    var faults: [String] = []
    let store = openStore(onFault: { faults.append($0) })
    defer { store.close() }

    let orphanId = UUID().uuidString
    XCTAssertFalse(store.syncConversation(makeBatch(id: orphanId, sessions: [])))
    XCTAssertFalse(store.syncConversation(makeBatch(id: orphanId, sessions: [makeChildItem()])))
    XCTAssertEqual(try store.listConversations(), [], "s1 欠落の新規同期で孤児会話を作らない")

    // 子先頭で渡しても seq 昇順ソートにより正常保存される。
    let id = UUID().uuidString
    XCTAssertTrue(
      store.syncConversation(
        makeBatch(
          id: id, title: "基準",
          sessions: [
            makeChildItem(id: "s2", seq: 5, entries: [.message(text: "c0")]),
            makeRootItem(entries: [.message(text: "r0")]),
          ])))
    XCTAssertTrue(
      store.markClosed(id: id, closure: .init(closedAt: Self.baseTime, origin: .gesture)))

    let invalidBatches: [[HarnessConversationStore.SessionSyncItem]] = [
      [makeRootItem(startSeq: 1), makeRootItem(startSeq: 1)],
      [makeChildItem(id: "", seq: 6)],
      [makeChildItem(id: "s3", seq: 6, parentId: "s3")],
      [makeChildItem(id: "s3", seq: 0)],
      [makeChildItem(id: "s3", seq: 6, agentSessionId: "")],
      [
        .init(
          id: "s1", seq: 1, kind: .claude, parentId: "s2", role: nil, roleSource: nil,
          model: nil, agentSessionId: "a", startSeq: 1, newEntries: [])
      ],
      [
        .init(
          id: "s3", seq: 6, kind: .codex, parentId: nil, role: "worker", roleSource: .user,
          model: nil, agentSessionId: "a", startSeq: 0, newEntries: [])
      ],
      [makeChildItem(id: "s3", seq: 6, startSeq: -1)],
      // 既存親 s2 (seq=5) より小さい seq の孫 s3 (seq=3)
      [makeChildItem(id: "s3", seq: 3, parentId: "s2")],
      // newEntries が空でも startSeq != nextSeq を拒否
      [makeRootItem(startSeq: 2, entries: [])],
      // 1 件目 s1 更新成功後に 2 件目 s2 で失敗 → 全体ロールバック
      [
        makeRootItem(startSeq: 1, entries: [.message(text: "r1")]),
        makeChildItem(id: "s2", seq: 5, startSeq: 0, entries: []),
      ],
      // 実 SQLITE_CONSTRAINT (CHECK length(role) > 0)
      [makeChildItem(id: "s3", seq: 6, role: "")],
    ]
    for sessions in invalidBatches {
      XCTAssertFalse(
        store.syncConversation(
          makeBatch(id: id, title: "汚染", clearClosure: true, sessions: sessions)))
    }
    XCTAssertTrue(store.isAvailable)
    XCTAssertEqual(faults, [], "書込時検証・DB 制約違反では onFault を発火しない")
    let loaded = try store.loadConversation(id: id)
    XCTAssertEqual(loaded.title, "基準")
    XCTAssertNotNil(loaded.closure, "ロールバックにより clearClosure も取り消される")
    XCTAssertEqual(loaded.sessions.map(\.id), ["s1", "s2"])
    XCTAssertEqual(loaded.sessions[0].entries, [.message(text: "r0")])
  }

  private struct TierOneCorruptionCase {
    let name: String
    let viaList: Bool
    let corrupt: (SQLiteDatabase, String) throws -> Void
  }

  private static func tierOneCorruptionCases() -> [TierOneCorruptionCase] {
    let insertSession = """
      INSERT INTO sessions (conversation_id, id, seq, kind, parent_id, role, role_source, agent_session_id)
      """
    return [
      .init(name: "header-closure-mismatch", viaList: false) { db, id in
        try db.run("PRAGMA ignore_check_constraints = ON", [])
        try db.run(
          "UPDATE conversations SET closed_at = 1, close_origin = NULL WHERE id = ?", [.text(id)])
      },
      .init(name: "load-lowercase-workspace-id", viaList: false) { db, id in
        try db.run(
          "UPDATE conversations SET workspace_id = ? WHERE id = ?",
          [.text("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"), .text(id)])
      },
      .init(name: "list-lowercase-workspace-id", viaList: true) { db, id in
        try db.run(
          "UPDATE conversations SET workspace_id = ? WHERE id = ?",
          [.text("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"), .text(id)])
      },
      .init(name: "list-missing-root-session", viaList: true) { db, id in
        try db.run("PRAGMA foreign_keys = OFF", [])
        try db.run(
          "\(insertSession) VALUES (?, 's2', 2, 'claude', 's1', 'worker', 'user', 'a2')",
          [.text(id)])
        try db.run("DELETE FROM sessions WHERE conversation_id = ? AND id = 's1'", [.text(id)])
      },
      .init(name: "missing-sessions", viaList: false) { db, id in
        try db.run("DELETE FROM sessions WHERE conversation_id = ?", [.text(id)])
      },
      .init(name: "load-missing-root-with-child", viaList: false) { db, id in
        try db.run("PRAGMA foreign_keys = OFF", [])
        try db.run(
          "\(insertSession) VALUES (?, 's2', 2, 'claude', 's1', 'worker', 'user', 'a2')",
          [.text(id)])
        try db.run("DELETE FROM sessions WHERE conversation_id = ? AND id = 's1'", [.text(id)])
      },
      .init(name: "load-non-topological-child-seq", viaList: false) { db, id in
        try db.run("PRAGMA foreign_keys = OFF", [])
        try db.run(
          """
          \(insertSession)
          VALUES (?, 's3', 2, 'claude', 's2', 'worker', 'user', 'a3'),
                 (?, 's2', 3, 'claude', 's1', 'worker', 'user', 'a2')
          """,
          [.text(id), .text(id)])
      },
      .init(name: "load-orphan-entry-with-corrupt-json", viaList: false) { db, id in
        try db.run("PRAGMA foreign_keys = OFF", [])
        try db.run(
          """
          INSERT INTO entries (conversation_id, session_id, seq, entry_type, payload_json, created_at)
          VALUES (?, 'ghost', 0, 'message', '{broken', 0)
          """,
          [.text(id)])
      },
      .init(name: "entry-seq-gap", viaList: false) { db, id in
        try db.run("UPDATE entries SET seq = 2 WHERE conversation_id = ? AND seq = 0", [.text(id)])
      },
    ] + approvalPolicyCorruptionCases()
  }

  private static func approvalPolicyCorruptionCases() -> [TierOneCorruptionCase] {
    [
      .init(name: "load-invalid-approval-policy", viaList: false) { db, id in
        try db.run("PRAGMA ignore_check_constraints = ON", [])
        try db.run("UPDATE conversations SET approval_policy = 'none' WHERE id = ?", [.text(id)])
      },
      .init(name: "list-invalid-approval-policy", viaList: true) { db, id in
        try db.run("PRAGMA ignore_check_constraints = ON", [])
        try db.run("UPDATE conversations SET approval_policy = 'none' WHERE id = ?", [.text(id)])
      },
    ]
  }

  /// 運転中 `loadConversation` / `listConversations` で Tier 1 構造破損を検知した場合は
  /// `.corruptConversation` ではなく破損エラーを返し、退避せず接続遮断して `onFault` を 1 回だけ通知する。
  func testLoadConversationTierOneCorruptionFaultsAndClosesStore() throws {
    for item in Self.tierOneCorruptionCases() {
      let folder = TestScratch.caseDir.appendingPathComponent(
        "\(item.name)/conversations", isDirectory: true)
      guard case .opened(let opened) = HarnessConversationPersistence.open(folder: folder) else {
        return XCTFail("\(item.name): 初期オープンに失敗")
      }
      var faults: [String] = []
      let store = HarnessConversationStore(opening: .opened(opened), onFault: { faults.append($0) })
      let id = seedConversation(in: store)
      try item.corrupt(opened.database.db, id)

      XCTAssertThrowsError(
        item.viaList
          ? try { _ = try store.listConversations() }()
          : try { _ = try store.loadConversation(id: id) }(),
        "\(item.name): 破損エラーを送出する"
      ) { error in
        if case HarnessStoreError.corruptConversation = error {
          XCTFail("\(item.name): Tier 1 破損を corruptConversation に丸めてはならない")
        }
      }
      XCTAssertFalse(store.isAvailable, "\(item.name): 接続を手放す")
      XCTAssertEqual(faults.count, 1, "\(item.name): onFault は 1 回")
      XCTAssertEqual(try quarantinedNames(in: folder), [], "\(item.name): 運転中は退避しない")
    }
  }

  /// `updateModelCache` は空 `configId` を拒否し、DB 書込失敗時はメモリキャッシュを維持する。
  /// 非永続（`close()` 後）はメモリキャッシュのみ更新して `true` を返す。
  func testUpdateModelCacheRejectsEmptyConfigIdAndPreservesMemoryOnFailure() throws {
    guard case .opened(let opened) = HarnessConversationPersistence.open() else {
      return XCTFail("初期オープンに失敗")
    }
    var faults: [String] = []
    let store = HarnessConversationStore(opening: .opened(opened), onFault: { faults.append($0) })
    let initial = HarnessModelChoice(
      configId: "model", currentValue: "m1", options: [.init(value: "m1", name: "M1")])
    let emptyConfig = HarnessModelChoice(configId: "", currentValue: "m1", options: [])
    let updated = HarnessModelChoice(
      configId: "model", currentValue: "m2", options: [.init(value: "m2", name: "M2")])

    XCTAssertFalse(store.updateModelCache(kind: .claude, choice: emptyConfig, at: Self.baseTime))
    XCTAssertNil(store.modelChoice(for: .claude))
    XCTAssertTrue(store.updateModelCache(kind: .claude, choice: initial, at: Self.baseTime))

    try opened.database.db.run(
      """
      CREATE TRIGGER block_model_cache BEFORE UPDATE ON model_caches
      BEGIN SELECT RAISE(ABORT, 'blocked'); END;
      """,
      [])
    XCTAssertFalse(store.updateModelCache(kind: .claude, choice: updated, at: Self.baseTime))
    XCTAssertEqual(store.modelChoice(for: .claude), initial, "DB 失敗時はメモリキャッシュを変えない")
    XCTAssertEqual(faults, [], "非破損 ABORT では onFault を発火しない")

    store.close()
    XCTAssertTrue(store.updateModelCache(kind: .claude, choice: updated, at: Self.baseTime))
    XCTAssertEqual(store.modelChoice(for: .claude), updated)
  }

  /// `deleteConversation(id:)` は小文字 UUID で `sessions`・`entries` ごと CASCADE 削除して
  /// 再オープン後も保持し、他会話を維持しつつ未存在 UUID は冪等成功する。
  /// 不正 UUID は `.invalidConversationId(raw)`、未存在読込は `.conversationNotFound(canonical)` を返す。
  func testDeleteConversationCascadesAndReportsIdAndNotFoundErrors() throws {
    let targetId = UUID().uuidString
    let keepId = UUID().uuidString
    do {
      let store = openStore()
      defer { store.close() }
      _ = seedConversation(
        in: store, id: targetId, title: "削除対象",
        entries: [.message(text: "r0")],
        children: [makeChildItem(entries: [.message(text: "c0")])])
      _ = seedConversation(in: store, id: keepId, title: "維持対象")

      try store.deleteConversation(id: targetId.lowercased())
      try store.deleteConversation(id: targetId.lowercased())
      XCTAssertEqual(try store.listConversations().map(\.id), [keepId])
      XCTAssertThrowsError(try store.loadConversation(id: targetId.lowercased())) { error in
        XCTAssertEqual(error as? HarnessStoreError, .conversationNotFound(targetId))
      }
      XCTAssertThrowsError(try store.deleteConversation(id: "not-a-uuid")) { error in
        XCTAssertEqual(error as? HarnessStoreError, .invalidConversationId("not-a-uuid"))
      }
      XCTAssertThrowsError(try store.loadConversation(id: "not-a-uuid")) { error in
        XCTAssertEqual(error as? HarnessStoreError, .invalidConversationId("not-a-uuid"))
      }
    }

    do {
      let raw = try rawDatabase()
      for table in ["conversations", "sessions", "entries"] {
        let col = table == "conversations" ? "id" : "conversation_id"
        let count = try raw.select(
          "SELECT COUNT(*) FROM \(table) WHERE \(col) = ?", [.text(targetId)]
        ) { $0.int64(at: 0) }.first
        XCTAssertEqual(count, 0, "\(table) から CASCADE 削除される")
      }
    }
    let reopened = openStore()
    defer { reopened.close() }
    XCTAssertEqual(try reopened.listConversations().map(\.id), [keepId])
  }

  private func makeBatch(
    id: String,
    title: String = "テスト",
    clearClosure: Bool = false,
    sessions: [HarnessConversationStore.SessionSyncItem]
  ) -> HarnessConversationStore.ConversationSyncBatch {
    .init(
      conversationId: id, cwd: "/repo/wt", workspaceId: Self.defaultWorkspaceId,
      workspaceRootPath: "/repo", title: title, createdAt: Self.baseTime,
      updatedAt: Self.baseTime, clearClosure: clearClosure, sessions: sessions)
  }
}
