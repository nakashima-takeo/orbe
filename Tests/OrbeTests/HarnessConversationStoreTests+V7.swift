import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {
  private static let commands = [
    HarnessACPAvailableCommand(name: "deploy", description: "本番へ反映する"),
    HarnessACPAvailableCommand(name: "$review", description: ""),
  ]

  func testV6MigrationAddsCLICommandsWithoutLoss() throws {
    let id = UUID().uuidString
    let before: HarnessSavedConversation
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: id, title: "v6既存会話", children: [makeChildItem()])
      before = try store.loadConversation(id: id)
      store.close()
    }
    try replaceWithV5Database(thenMigrateTo: 6)

    let migrated = openStore()
    XCTAssertEqual(try quarantinedNames(), [], "v6 からの移行で退避が発生しない")
    XCTAssertEqual(try migrated.loadConversation(id: id), before)
    XCTAssertEqual(migrated.loadCLICommands(kind: .claude, cwd: "/repo"), [])
    XCTAssertTrue(migrated.updateCLICommands(Self.commands, kind: .claude, cwd: "/repo"))
    migrated.close()

    let reopened = openStore()
    defer { reopened.close() }
    XCTAssertEqual(reopened.loadCLICommands(kind: .claude, cwd: "/repo"), Self.commands)
    XCTAssertEqual(reopened.loadCLICommands(kind: .codex, cwd: "/repo"), [])
    XCTAssertEqual(reopened.loadCLICommands(kind: .claude, cwd: "/repo/wt"), [])
  }

  func testV7MigrationPreservesCLICommandsAndStashesAndAllowsUnstartedDrafts() throws {
    let id = UUID()
    let items = [HarnessStashItem(seq: 9, text: "既存の文")]
    let store = openStore()
    _ = seedConversation(in: store, id: id.uuidString)
    store.saveStash(items, scope: .conversation(id))
    store.close()
    try replaceWithV5Database(thenMigrateTo: 7)
    try HarnessConversationDatabase(rawDatabase()).upsertCLICommands(
      Self.commands, kind: .claude, cwd: "/repo", updatedAt: Self.baseTime, limit: 1)

    let migrated = openStore()
    defer { migrated.close() }
    let db = try migrated.requireDatabase().db
    XCTAssertEqual(try quarantinedNames(), [])
    XCTAssertEqual(try db.select("PRAGMA user_version", []) { $0.int(at: 0) }, [10])
    XCTAssertEqual(migrated.loadCLICommands(kind: .claude, cwd: "/repo"), Self.commands)
    XCTAssertEqual(try migrated.loadStash(scope: .conversation(id)), items)
    for scope in [HarnessConversationScope.home, .conversation(UUID())] {
      migrated.saveStash(items, scope: scope)
      migrated.scheduleComposerDraftSave("書きかけ", scope: scope)
      migrated.flushPendingComposerDrafts()
      XCTAssertEqual(try migrated.loadStash(scope: scope), items)
      XCTAssertEqual(try migrated.requireDatabase().loadComposerDraft(scope: scope), "書きかけ")
    }
  }

  func testOrphanedStashAbortsMigrationFromV5() throws {
    try assertOrphanedStashAbortsMigration(from: 5)
  }

  func testOrphanedStashAbortsMigrationFromV6() throws {
    try assertOrphanedStashAbortsMigration(from: 6)
  }

  func testOrphanedStashAbortsMigrationFromV7() throws {
    try assertOrphanedStashAbortsMigration(from: 7)
  }

  private func assertOrphanedStashAbortsMigration(from version: Int32) throws {
    openStore().close()
    try replaceWithV5Database(thenMigrateTo: version)
    let id = UUID()
    do {
      let raw = try rawDatabase()
      try raw.exec("PRAGMA foreign_keys = OFF")
      try raw.run("INSERT INTO stashes VALUES (?, 5, '原本')", [.uuid(id)])
    }

    let refused = openStore()
    XCTAssertFalse(refused.isAvailable)
    XCTAssertTrue(refused.unavailableReason?.contains("foreign_key_check") == true)
    refused.close()
    XCTAssertEqual(try quarantinedNames(), [])
    let raw = try rawDatabase()
    XCTAssertEqual(try raw.select("PRAGMA user_version", []) { $0.int(at: 0) }, [Int(version)])
    XCTAssertEqual(try raw.select("PRAGMA foreign_key_check(stashes)", []) { _ in 1 }, [1])
    XCTAssertEqual(
      try raw.select("SELECT text FROM stashes WHERE conversation_id = ? AND seq = 5", [.uuid(id)])
      {
        $0.text(at: 0)
      }, ["原本"])
  }

  func testBrokenCLICommandsRowIsTreatedAsMissingUntilOverwritten() throws {
    do {
      let store = openStore()
      store.updateCLICommands(Self.commands, kind: .codex, cwd: "/repo")
      store.close()
    }
    try rawDatabase().run("UPDATE cli_commands SET commands_json = '{broken'", [])

    let store = openStore()
    XCTAssertEqual(try quarantinedNames(), [], "壊れた控えで DB を退避しない")
    XCTAssertEqual(store.loadCLICommands(kind: .codex, cwd: "/repo"), [])
    XCTAssertTrue(store.updateCLICommands(Self.commands, kind: .codex, cwd: "/repo"))
    store.close()

    let reopened = openStore()
    defer { reopened.close() }
    XCTAssertEqual(reopened.loadCLICommands(kind: .codex, cwd: "/repo"), Self.commands)
  }

  func testCLICommandsKeepsMostRecentlyUpdatedLists() throws {
    do {
      let store = openStore(retention: .init(maxCLICommandLists: 2))
      for (offset, cwd) in ["/a", "/b", "/a", "/c"].enumerated() {
        store.updateCLICommands(
          Self.commands, kind: .claude, cwd: cwd,
          at: Self.baseTime.addingTimeInterval(TimeInterval(offset)))
      }
      store.close()
    }
    let store = openStore()
    defer { store.close() }
    XCTAssertEqual(
      ["/a", "/b", "/c"].map { store.loadCLICommands(kind: .claude, cwd: $0).count }, [2, 0, 2])
  }
}
