import OrbeTestSupport
import XCTest

@testable import Orbe

final class StateDatabaseTests: OrbeTestCase {
  private static let schemaV1 = "CREATE TABLE item (name TEXT NOT NULL)"
  private static let schemaV2 = "CREATE TABLE entry (title TEXT NOT NULL)"

  private var folder: URL { TestScratch.caseDir.appendingPathComponent("items") }

  private func quarantinedFolders() throws -> [URL] {
    let dir = folder.deletingLastPathComponent()
    return try FileManager.default.contentsOfDirectory(atPath: dir.path)
      .filter {
        $0.range(of: #"^items-broken-\d{8}-\d{6}$"#, options: .regularExpression) != nil
      }
      .sorted().map { dir.appendingPathComponent($0) }
  }

  private func seedVersion1(_ names: [String], in folder: URL? = nil) throws {
    let db = try XCTUnwrap(
      StateDatabase.open(folder: folder ?? self.folder, version: 1, schema: Self.schemaV1) { _ in ()
      }.opened?.database)
    try db.transaction {
      for name in names {
        let insert = try db.prepare("INSERT INTO item VALUES (?)")
        try insert.bind([.text(name)])
        _ = try insert.step()
      }
    }
  }

  private func names(_ db: SQLiteDatabase) throws -> [String] {
    let select = try db.prepare("SELECT name FROM item ORDER BY rowid")
    var names: [String] = []
    while try select.step() { names.append(select.text(at: 0) ?? "") }
    return names
  }

  private func names(inVersion1At folder: URL) throws -> [String] {
    try names(
      XCTUnwrap(
        StateDatabase.open(folder: folder, version: 1, schema: Self.schemaV1) { _ in () }.opened?
          .database)
    )
  }

  private func databaseFile(in folder: URL) throws -> URL {
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
      .filter { !$0.hasSuffix("-wal") && !$0.hasSuffix("-shm") }
    XCTAssertEqual(names.count, 1, "DB の本体は 1 つ: \(names)")
    return folder.appendingPathComponent(try XCTUnwrap(names.first))
  }

  private func tableCount(_ db: SQLiteDatabase, named name: String) throws -> Int64 {
    let statement = try db.prepare("SELECT count(*) FROM sqlite_master WHERE name = ?")
    try statement.bind([.text(name)])
    XCTAssertTrue(try statement.step())
    return statement.int64(at: 0)
  }

  private static let childTable = """
    CREATE TABLE child (
      id INTEGER PRIMARY KEY,
      parent_id INTEGER NOT NULL REFERENCES parent (id) ON DELETE CASCADE)
    """
  private static let parentAndChildV1 = """
    CREATE TABLE parent (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
    \(childTable)
    """
  private static let parentAndChildV2 = """
    CREATE TABLE parent (id INTEGER PRIMARY KEY, name TEXT NOT NULL, note TEXT);
    \(childTable)
    """

  private func seedParentAndChild() throws {
    try XCTUnwrap(
      StateDatabase.open(folder: folder, version: 1, schema: Self.parentAndChildV1) { _ in () }
        .opened?.database
    ).exec("INSERT INTO parent VALUES (1, '親'); INSERT INTO child VALUES (1, 1)")
  }

  private static func rebuildParent(keeping: String) -> StateDatabase.Migration {
    StateDatabase.Migration(from: 1) { db in
      try db.exec(
        """
        CREATE TABLE parent_new (id INTEGER PRIMARY KEY, name TEXT NOT NULL, note TEXT);
        INSERT INTO parent_new (id, name) SELECT id, name FROM parent WHERE \(keeping);
        DROP TABLE parent;
        ALTER TABLE parent_new RENAME TO parent
        """)
    }
  }

  private func assertStartsEmpty(
    _ db: SQLiteDatabase?, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let db = try XCTUnwrap(db, "使えない DB は退避して空で始める", file: file, line: line)
    XCTAssertEqual(try tableCount(db, named: "entry"), 1, "新しい版の表がある", file: file, line: line)
    XCTAssertEqual(try tableCount(db, named: "item"), 0, "元の中身は持ち込まない", file: file, line: line)
  }

  private func denyEntryCreation(in dir: URL) throws {
    let fm = FileManager.default
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
    let probe = dir.appendingPathComponent("probe")
    if (try? Data().write(to: probe)) != nil {
      try? fm.removeItem(at: probe)
      throw XCTSkip("ディレクトリ権限が効かない環境（root 等）では退避の失敗を作れない")
    }
  }

  func testNonDatabaseIsQuarantinedWithItsBytesAndStartsEmpty() throws {
    try seedVersion1(["kept"])
    let garbage = Data("これは SQLite の DB ではない".utf8)
    try garbage.write(to: databaseFile(in: folder))

    let db = StateDatabase.open(folder: folder, version: 2, schema: Self.schemaV2) { _ in () }
      .opened?.database

    try assertStartsEmpty(db)
    let quarantined = try quarantinedFolders()
    XCTAssertEqual(quarantined.count, 1, "フォルダごと退避される")
    XCTAssertEqual(
      try Data(contentsOf: databaseFile(in: XCTUnwrap(quarantined.first))), garbage,
      "DB でないバイト列は元のまま残る")
  }

  func testDatabaseCorruptedInsideIsQuarantined() throws {
    try seedVersion1((0..<200).map { "行 \($0) " + String(repeating: "x", count: 100) })
    let file = try databaseFile(in: folder)
    let handle = try FileHandle(forWritingTo: file)
    try handle.seek(toOffset: 4096)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: 4096))
    try handle.close()

    let db = StateDatabase.open(folder: folder, version: 1, schema: Self.schemaV1) { _ in () }
      .opened?.database

    XCTAssertEqual(try quarantinedFolders().count, 1, "中の壊れも退避する")
    XCTAssertEqual(try names(XCTUnwrap(db)), [], "空で始まる")
  }

  func testAnOlderVersionWithoutAMigrationIsQuarantinedWithReadableContent() throws {
    try seedVersion1(["版 1 の中身"])

    let db = StateDatabase.open(folder: folder, version: 2, schema: Self.schemaV2) { _ in () }
      .opened?.database

    try assertStartsEmpty(db)
    let quarantined = try XCTUnwrap(quarantinedFolders().first)
    XCTAssertEqual(try names(inVersion1At: quarantined), ["版 1 の中身"], "退避物を開くと元の中身が読める")
  }

  func testQuarantineKeepsOnlyTheNewestFolderAndLeavesTheJSONQuarantine() throws {
    let dir = folder.deletingLastPathComponent()
    let staleFolder = dir.appendingPathComponent("items-broken-19700101-000000")
    let jsonQuarantine = dir.appendingPathComponent("items-broken-19700101-000000.json")
    try FileManager.default.createDirectory(at: staleFolder, withIntermediateDirectories: true)
    try Data("旧 JSON の退避物".utf8).write(to: jsonQuarantine)
    try seedVersion1(["版 1 の中身"])

    _ =
      StateDatabase.open(folder: folder, version: 2, schema: Self.schemaV2) { _ in () }.opened?
      .database

    let quarantined = try quarantinedFolders()
    XCTAssertEqual(quarantined.count, 1, "退避物のフォルダは最新 1 件だけ")
    XCTAssertEqual(
      try names(inVersion1At: XCTUnwrap(quarantined.first)), ["版 1 の中身"], "残るのは今回の原本")
    XCTAssertEqual(
      try Data(contentsOf: jsonQuarantine), Data("旧 JSON の退避物".utf8),
      "拡張子の違う同じ名前の退避物は消さない")
  }

  func testConnectionIsWithheldWhileQuarantineFailsAndQuarantineIsRetriedOnNextOpen() throws {
    let parent = TestScratch.caseDir.appendingPathComponent("state")
    let folder = parent.appendingPathComponent("items")
    try seedVersion1(["版 1 の中身"], in: folder)

    try denyEntryCreation(in: parent)
    XCTAssertNil(
      StateDatabase.open(folder: folder, version: 2, schema: Self.schemaV2) { _ in () }.opened?
        .database,
      "退避できなければ接続を返さない（原本に新しい版を作らない）")

    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
    let db = StateDatabase.open(folder: folder, version: 2, schema: Self.schemaV2) { _ in () }
      .opened?.database

    try assertStartsEmpty(db)
    let quarantined = try XCTUnwrap(
      FileManager.default.contentsOfDirectory(atPath: parent.path)
        .first { $0.hasPrefix("items-broken-") })
    XCTAssertEqual(
      try names(inVersion1At: parent.appendingPathComponent(quarantined)), ["版 1 の中身"],
      "失敗の間も原本は元のまま残り、やり直した退避で守られる")
  }

  func testReadOnlyDatabaseIsNeitherMovedNorOpened() throws {
    try seedVersion1(["版 1 の中身"])
    let file = try databaseFile(in: folder)
    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)

    XCTAssertNil(
      StateDatabase.open(folder: folder, version: 1, schema: Self.schemaV1) { _ in () }.opened?
        .database)

    XCTAssertEqual(try quarantinedFolders(), [], "健全かもしれない原本を退避しない")
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    XCTAssertEqual(try names(inVersion1At: folder), ["版 1 の中身"], "原本は元の場所に元のまま残る")
  }

  func testUnopenableDatabaseIsNeitherQuarantinedNorOpened() throws {
    try seedVersion1(["版 1 の中身"])
    let file = try databaseFile(in: folder)
    let fm = FileManager.default
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
    if (try? FileHandle(forReadingFrom: file)) != nil {
      try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
      throw XCTSkip("ファイル権限が効かない環境（root 等）では開けない DB を作れない")
    }

    XCTAssertNil(
      StateDatabase.open(folder: folder, version: 1, schema: Self.schemaV1) { _ in () }.opened?
        .database)

    XCTAssertEqual(try quarantinedFolders(), [], "確かめられなかっただけの原本を退避しない")
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    XCTAssertEqual(try names(inVersion1At: folder), ["版 1 の中身"], "原本は元の場所に元のまま残る")
  }

  func testAnOlderVersionIsMigratedInPlace() throws {
    try seedVersion1(["版 1 の中身"])
    let migration = StateDatabase.Migration(from: 1) { db in
      try db.exec(
        "\(Self.schemaV2); INSERT INTO entry (title) SELECT name FROM item; DROP TABLE item")
    }

    let db = try XCTUnwrap(
      StateDatabase.open(
        folder: folder, version: 2, schema: Self.schemaV2, migrations: [migration]
      ) { db in
        try db.select("SELECT title FROM entry", []) { $0.text(at: 0) ?? "" }
      }.opened)

    XCTAssertEqual(db.contents, ["版 1 の中身"])
    XCTAssertEqual(try quarantinedFolders(), [], "移せた DB は退避しない")
  }

  func testAFailedMigrationLeavesTheDatabaseUntouchedAndUnused() throws {
    try seedVersion1(["版 1 の中身"])
    let migration = StateDatabase.Migration(from: 1) { db in
      try db.exec("ALTER TABLE item RENAME TO entry; ALTER TABLE missing ADD COLUMN x")
    }

    let opening = StateDatabase.open(
      folder: folder, version: 2, schema: Self.schemaV2, migrations: [migration]
    ) { _ in () }

    guard case .refused(let reason) = opening else { return XCTFail("移行に失敗した DB の使用が拒否されませんでした") }
    XCTAssertEqual(reason, "cannot be migrated from version 1: SQLite 1: no such table: missing")
    XCTAssertEqual(try quarantinedFolders(), [])
    XCTAssertEqual(try names(inVersion1At: folder), ["版 1 の中身"], "巻き戻って版 1 のまま")
  }

  func testAMigrationThatLeavesAnotherShapeIsRolledBackAndUnused() throws {
    try seedVersion1(["版 1 の中身"])
    let migration = StateDatabase.Migration(from: 1) { db in
      try db.exec("ALTER TABLE item RENAME TO entry")
    }

    guard
      case .refused(let reason) = StateDatabase.open(
        folder: folder, version: 2, schema: Self.schemaV2, migrations: [migration],
        read: { _ in () })
    else { return XCTFail("形の違う移行は使わない") }

    XCTAssertTrue(reason.contains("differ from version 2"), reason)
    XCTAssertEqual(try quarantinedFolders(), [])
    XCTAssertEqual(try names(inVersion1At: folder), ["版 1 の中身"], "巻き戻って版 1 のまま")
  }

  func testAMigrationCanRebuildAReferencedTableAndKeepsTheChildRows() throws {
    try seedParentAndChild()

    let opened = try XCTUnwrap(
      StateDatabase.open(
        folder: folder, version: 2, schema: Self.parentAndChildV2,
        migrations: [Self.rebuildParent(keeping: "1 = 1")]
      ) { db in
        try db.select("SELECT count(*) FROM child", []) { $0.int(at: 0) }
      }.opened)

    XCTAssertEqual(opened.contents, [1], "子の行は残る")
    XCTAssertEqual(try quarantinedFolders(), [])
  }

  func testAMigrationThatLeavesAnOrphanedChildRowIsRolledBackAndUnused() throws {
    try seedParentAndChild()

    guard
      case .refused(let reason) = StateDatabase.open(
        folder: folder, version: 2, schema: Self.parentAndChildV2,
        migrations: [Self.rebuildParent(keeping: "id <> 1")], read: { _ in () })
    else { return XCTFail("外部キーの食い違う移行は使わない") }

    XCTAssertEqual(reason, "cannot be migrated from version 1: foreign keys are broken in child")
    XCTAssertEqual(try quarantinedFolders(), [])
    let kept = try XCTUnwrap(
      StateDatabase.open(folder: folder, version: 1, schema: Self.parentAndChildV1) { db in
        try db.select("SELECT count(*) FROM parent", []) { $0.int(at: 0) }
      }.opened)
    XCTAssertEqual(kept.contents, [1], "巻き戻って版 1 のまま")
  }

  func testANewerVersionIsLeftUntouchedAndRefused() throws {
    try seedVersion1(["版 1 の中身"])

    do {
      let db = try XCTUnwrap(
        StateDatabase.open(folder: folder, version: 1, schema: Self.schemaV1) { _ in () }.opened?
          .database)
      try db.exec("PRAGMA user_version = 3")
    }

    guard
      case .refused(let reason) = StateDatabase.open(
        folder: folder, version: 2, schema: Self.schemaV2, read: { _ in () })
    else { return XCTFail("新しい版は使わない") }
    XCTAssertTrue(reason.contains("version 3"), reason)
    XCTAssertEqual(try quarantinedFolders(), [], "新しい版は退避しない")
    let kept = StateDatabase.open(folder: folder, version: 3, schema: Self.schemaV1) { _ in () }
    XCTAssertEqual(try names(XCTUnwrap(kept.opened?.database)), ["版 1 の中身"])
  }

  func testTablesThatDifferFromTheVersionAreQuarantined() throws {
    try seedVersion1(["版 1 の中身"])

    let db = StateDatabase.open(
      folder: folder, version: 1, schema: "CREATE TABLE item (name TEXT NOT NULL, extra TEXT)"
    ) { _ in () }.opened?.database

    XCTAssertNotNil(db, "退避して空で始める")
    XCTAssertEqual(try quarantinedFolders().count, 1)
  }

  func testTablesWrittenDifferentlyButShapedTheSameAreKept() throws {
    try seedVersion1(["版 1 の中身"])

    let db = StateDatabase.open(
      folder: folder, version: 1, schema: "CREATE  TABLE \"item\" (\n  name   TEXT NOT NULL\n)"
    ) { _ in () }.opened?.database

    XCTAssertEqual(try names(XCTUnwrap(db)), ["版 1 の中身"])
    XCTAssertEqual(try quarantinedFolders(), [])
  }
}
