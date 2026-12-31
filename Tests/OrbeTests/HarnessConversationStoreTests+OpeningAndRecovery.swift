import Foundation
import OrbeTestSupport
import SQLite3
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {

  func testStartupStructuralVerificationQuarantinesBrokenDatabase() throws {
    for (name, corrupt) in Self.structuralCorruptionCases() + Self.stashCorruptionCases() {
      let harnessDir = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
      let folder = harnessDir.appendingPathComponent("conversations", isDirectory: true)
      let sibling = harnessDir.appendingPathComponent("config", isDirectory: true)
      try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)

      let id = UUID().uuidString
      do {
        let store = openStore(folder: folder)
        _ = seedConversation(in: store, id: id)
        store.close()
      }
      do {
        let raw = try rawDatabase(in: folder)
        try raw.run("PRAGMA foreign_keys = OFF", [])
        try corrupt(raw, id)
      }

      let recovered = openStore(folder: folder)
      defer { recovered.close() }
      XCTAssertTrue(recovered.isAvailable, "\(name): 退避後に空 DB で起動できる")
      XCTAssertEqual(try recovered.listConversations(), [], "\(name): 再作成後は空")
      XCTAssertEqual(try quarantinedNames(in: folder).count, 1, "\(name): フォルダ退避される")
      XCTAssertTrue(FileManager.default.fileExists(atPath: sibling.path), "\(name): 兄弟を消さない")
    }

    let rawFolder = TestScratch.caseDir
      .appendingPathComponent("not-a-db/conversations", isDirectory: true)
    try FileManager.default.createDirectory(at: rawFolder, withIntermediateDirectories: true)
    try Data("not-sqlite".utf8).write(to: rawFolder.appendingPathComponent("db.sqlite"))
    let recovered = openStore(folder: rawFolder)
    defer { recovered.close() }
    XCTAssertTrue(recovered.isAvailable)
    XCTAssertEqual(try quarantinedNames(in: rawFolder).count, 1)
  }

  private static func structuralCorruptionCases()
    -> [(String, (SQLiteDatabase, String) throws -> Void)]
  {
    let insertSession = """
      INSERT INTO sessions (conversation_id, id, seq, kind, parent_id, agent, agent_source, agent_session_id)
      """
    return [
      (
        "fk-violation",
        { db, _ in
          try db.run(
            "\(insertSession) VALUES (?, 's1', 1, 'claude', NULL, NULL, NULL, 'a')",
            [.text(UUID().uuidString)])
        }
      ),
      (
        "lowercase-uuid",
        { db, id in
          let lower = id.lowercased()
          for table in ["entries", "sessions"] {
            try db.run(
              "UPDATE \(table) SET conversation_id = ? WHERE conversation_id = ?",
              [.text(lower), .text(id)])
          }
          try db.run("UPDATE conversations SET id = ? WHERE id = ?", [.text(lower), .text(id)])
        }
      ),
      (
        "lowercase-workspace-id",
        { db, id in
          try db.run(
            "UPDATE conversations SET workspace_id = ? WHERE id = ?",
            [.text("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"), .text(id)])
        }
      ),
      (
        "orphan-conversation-no-root",
        { db, id in
          try db.run("DELETE FROM entries WHERE conversation_id = ?", [.text(id)])
          try db.run("DELETE FROM sessions WHERE conversation_id = ?", [.text(id)])
        }
      ),
      (
        "non-topological-child-seq",
        { db, id in
          try db.run(
            """
            \(insertSession)
            VALUES (?, 's3', 2, 'claude', 's2', 'worker', 'user', 'a3'),
                   (?, 's2', 3, 'claude', 's1', 'worker', 'user', 'a2')
            """,
            [.text(id), .text(id)])
        }
      ),
      (
        "entry-seq-gap",
        { db, id in
          try db.run(
            "UPDATE entries SET seq = 2 WHERE conversation_id = ? AND seq = 0", [.text(id)])
        }
      ),
    ]
  }

  private static func stashCorruptionCases()
    -> [(String, (SQLiteDatabase, String) throws -> Void)]
  {
    [
      ("stash-invalid-id", { db, _ in try insertStash(db, "invalid", 1, "本文") }),
      ("stash-zero-seq", { db, id in try insertStash(db, id, 0, "本文") }),
      ("stash-empty-text", { db, id in try insertStash(db, id, 1, "") }),
      (
        "stash-real-seq",
        { db, id in try db.run("INSERT INTO stashes VALUES (?, 1.5, 'a')", [.text(id)]) }
      ),
      ("home-stash-blob", { db, _ in try db.exec("INSERT INTO home_stashes VALUES (1, X'41')") }),
      ("draft-null-id", { db, _ in try db.exec("INSERT INTO composer_drafts VALUES (NULL, 'a')") }),
      (
        "home-draft-blob",
        { db, _ in try db.exec("INSERT INTO home_composer_draft VALUES (1, X'41')") }
      ),
      (
        "stash-invalid-utf8",
        { db, id in
          try db.run("INSERT INTO stashes VALUES (?, 1, CAST(X'FF' AS TEXT))", [.text(id)])
        }
      ),
      (
        "home-stash-invalid-utf8",
        { db, _ in try db.exec("INSERT INTO home_stashes VALUES (1, CAST(X'FF' AS TEXT))") }
      ),
      (
        "draft-invalid-utf8",
        { db, id in
          try db.run("INSERT INTO composer_drafts VALUES (?, CAST(X'FF' AS TEXT))", [.text(id)])
        }
      ),
      (
        "home-draft-invalid-utf8",
        { db, _ in try db.exec("INSERT INTO home_composer_draft VALUES (1, CAST(X'FF' AS TEXT))") }
      ),
    ]
  }

  private static func insertStash(
    _ db: SQLiteDatabase, _ conversationId: String, _ seq: Int64, _ text: String
  ) throws {
    try db.run("PRAGMA ignore_check_constraints = ON", [])
    try db.run(
      "INSERT INTO stashes (conversation_id, seq, text) VALUES (?, ?, ?)",
      [.text(conversationId), .integer(seq), .text(text)])
  }

  func testThreeTierCorruptionBoundaryIsolatesEntryAndModelCache() throws {
    let goodId = UUID().uuidString
    let badJSONId = UUID().uuidString
    let badUTF8Id = UUID().uuidString
    let badTypeId = UUID().uuidString
    let codexChoice = HarnessModelChoice(
      configId: "model", currentValue: "m1", options: [.init(value: "m1", name: "M1")])
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: goodId, title: "健全")
      _ = seedConversation(in: store, id: badJSONId, title: "JSON破損")
      _ = seedConversation(in: store, id: badUTF8Id, title: "UTF8破損")
      _ = seedConversation(in: store, id: badTypeId, title: "種別不一致")
      store.updateModelCache(kind: .claude, choice: codexChoice, at: Self.baseTime)
      store.updateModelCache(kind: .codex, choice: codexChoice, at: Self.baseTime)
      store.close()
    }
    do {
      let raw = try rawDatabase()
      try raw.run(
        "UPDATE entries SET payload_json = '{\"type\":\"unknown\"}' WHERE conversation_id = ?",
        [.text(badJSONId)]
      )
      try raw.run(
        "UPDATE entries SET payload_json = X'FF' WHERE conversation_id = ?",
        [.text(badUTF8Id)]
      )
      try raw.run(
        "UPDATE entries SET entry_type = 'thought' WHERE conversation_id = ?",
        [.text(badTypeId)]
      )
      try raw.run("UPDATE model_caches SET options_json = '{broken' WHERE kind = 'claude'", [])
    }

    var faults: [String] = []
    let store = openStore(onFault: { faults.append($0) })
    defer { store.close() }
    XCTAssertTrue(store.isAvailable)
    XCTAssertEqual(try quarantinedNames(), [], "個別行破損はフォルダ退避しない")
    XCTAssertEqual(
      Set(try store.listConversations().map(\.id)), [goodId, badJSONId, badUTF8Id, badTypeId])
    XCTAssertEqual(try store.loadConversation(id: goodId).title, "健全")

    for corruptId in [badJSONId, badUTF8Id, badTypeId] {
      XCTAssertThrowsError(try store.loadConversation(id: corruptId)) { error in
        XCTAssertEqual(error as? HarnessStoreError, .corruptConversation(corruptId))
      }
    }
    XCTAssertEqual(faults, [], "個別会話破損では onFault を発火しない")
    XCTAssertTrue(store.isAvailable, "個別会話破損でストアを停止しない")
    XCTAssertNil(store.modelChoice(for: .claude))
    XCTAssertEqual(store.modelChoice(for: .codex), codexChoice)
  }

  func testExclusiveLockSecondInstanceRefusedCloseReleasesAndOrbeStateDirIsolation() throws {
    var faults: [String] = []
    let first = openStore(onFault: { faults.append($0) })
    let id = seedConversation(in: first, title: "first")

    let second = openStore()
    XCTAssertFalse(second.isAvailable)
    XCTAssertEqual(try quarantinedNames(), [], "排他競合で退避しない")
    XCTAssertFalse(second.appendInputHistory(cwd: "/a", text: "blocked"))
    XCTAssertTrue(first.appendInputHistory(cwd: "/a", text: "allowed"))

    first.close()
    XCTAssertEqual(faults, [], "明示 close は onFault を発火しない")

    let reopened = openStore()
    defer { reopened.close() }
    XCTAssertTrue(reopened.isAvailable)
    XCTAssertEqual(try reopened.loadConversation(id: id).title, "first")
    XCTAssertEqual(try reopened.loadInputHistory(cwd: "/a").map(\.text), ["allowed"])

    let savedOverride = HarnessConversationPersistence.folderOverride
    let customState = TestScratch.caseDir.appendingPathComponent("state-env", isDirectory: true)
    TestEnvironment.set(["ORBE_STATE_DIR": customState.path])
    HarnessConversationPersistence.folderOverride = nil
    defer { HarnessConversationPersistence.folderOverride = savedOverride }
    XCTAssertEqual(
      HarnessConversationPersistence.folder?.path,
      customState.appendingPathComponent("harness/conversations").path
    )
  }

  func testRuntimeCorruptionFaultsOnceWithoutQuarantineWhileConstraintKeepsStoreOpen() throws {
    guard case .opened(let opened) = HarnessConversationPersistence.open() else {
      return XCTFail("初期オープンに失敗した")
    }
    var faults: [String] = []
    let store = HarnessConversationStore(opening: .opened(opened), onFault: { faults.append($0) })
    let id = seedConversation(in: store, entries: [.message(text: "ok")])

    let duplicateOK = store.syncConversation(
      .init(
        conversationId: id, cwd: "/repo/wt", workspaceId: Self.defaultWorkspaceId,
        workspaceRootPath: "/repo",
        title: "rollback-title", createdAt: Self.baseTime, updatedAt: Self.baseTime,
        clearClosure: false,
        sessions: [makeRootItem(startSeq: 0, entries: [.message(text: "dup")])]
      )
    )
    XCTAssertFalse(duplicateOK)
    XCTAssertTrue(store.isAvailable)
    XCTAssertEqual(faults, [])
    XCTAssertEqual(try store.loadConversation(id: id).title, "初回会話")

    try opened.database.db.run("PRAGMA ignore_check_constraints = ON", [])
    try opened.database.db.run(
      "UPDATE conversations SET closed_at = 1, close_origin = NULL WHERE id = ?",
      [.text(id)]
    )
    try opened.database.db.run("PRAGMA ignore_check_constraints = OFF", [])

    XCTAssertThrowsError(try store.listConversations())
    XCTAssertFalse(store.isAvailable)
    XCTAssertEqual(faults.count, 1)
    XCTAssertEqual(try quarantinedNames(), [], "運転中破損の退避は次回起動へ委ねる")
    XCTAssertFalse(store.appendInputHistory(cwd: "/repo/wt", text: "after-fault"))
    XCTAssertThrowsError(try store.listConversations()) { error in
      guard case HarnessStoreError.databaseUnavailable = error else {
        return XCTFail("期待と異なるエラー: \(error)")
      }
    }
    XCTAssertEqual(faults.count, 1, "onFault は 1 回のみ発火する")
  }

  func testPruneClosedConversationsRespectsHoldingOrderAndOpenConversations() throws {
    let t0 = Self.baseTime
    let openId = UUID().uuidString
    let heldId = UUID().uuidString
    let id1 = "00000000-0000-4000-8000-000000000001"
    let id2 = "00000000-0000-4000-8000-000000000002"
    let id3 = "00000000-0000-4000-8000-000000000003"
    do {
      let store = openStore(pruneOnOpen: false)
      _ = seedConversation(in: store, id: openId, at: t0)
      _ = seedConversation(in: store, id: heldId, at: t0, children: [makeChildItem()])
      _ = seedConversation(in: store, id: id1, at: t0, children: [makeChildItem()])
      _ = seedConversation(in: store, id: id2, at: t0.addingTimeInterval(1))
      _ = seedConversation(in: store, id: id3, at: t0.addingTimeInterval(1))
      store.markClosed(id: heldId, closure: .init(closedAt: t0, origin: .gesture))
      store.markClosed(id: id1, closure: .init(closedAt: t0.addingTimeInterval(10), origin: .agent))
      store.markClosed(id: id2, closure: .init(closedAt: t0.addingTimeInterval(20), origin: .agent))
      store.markClosed(id: id3, closure: .init(closedAt: t0.addingTimeInterval(20), origin: .agent))
      store.close()
    }

    do {
      let noPrune = openStore(
        retention: .init(maxClosedConversations: 1), pruneOnOpen: false)
      XCTAssertEqual(try noPrune.listConversations().count, 5)
      noPrune.close()
    }

    let pruned = openStore(
      retention: .init(maxClosedConversations: 1),
      pruneOnOpen: true,
      holding: [heldId.lowercased()]
    )
    let remaining = Set(try pruned.listConversations().map(\.id))
    XCTAssertEqual(remaining, [openId, heldId, id3])
    pruned.close()

    let raw = try rawDatabase()
    let orphanCount = try raw.select(
      "SELECT COUNT(*) FROM sessions WHERE conversation_id IN (?, ?)",
      [.text(id1), .text(id2)]
    ) { $0.int64(at: 0) }.first
    XCTAssertEqual(orphanCount, 0, "超過会話の子セッションも CASCADE 削除される")
  }
}
