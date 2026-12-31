import Foundation
import SQLite3
import os

enum StateDatabase {
  private static let fileName = "db.sqlite"

  struct Opened<Contents> {
    let database: SQLiteDatabase
    let contents: Contents
  }

  enum Opening<Contents> {
    case opened(Opened<Contents>)
    case refused(String)

    var opened: Opened<Contents>? {
      if case .opened(let opened) = self { opened } else { nil }
    }
  }

  struct Migration {
    let from: Int32
    let run: (SQLiteDatabase) throws -> Void
  }

  static func open<Contents>(
    folder: URL, version: Int32, schema: String, migrations: [Migration] = [],
    read: (SQLiteDatabase) throws -> Contents
  ) -> Opening<Contents> {
    precondition(version >= 1, "版 0 は空の DB と区別できない")
    let url = folder.appendingPathComponent(fileName)
    guard makeFolder(folder) else { return .refused("folder cannot be created") }
    let expected: [String]
    do {
      expected = try shape(ofSchema: schema)
    } catch {
      return refuse(url, "schema cannot be built", error: error)
    }
    func recreate(_ reason: String, detail: String? = nil) -> Opening<Contents> {
      Log.state.error(
        """
        unusable database \(folder.lastPathComponent, privacy: .public): \(reason, privacy: .public) \
        (\(url.path, privacy: .private) \(detail ?? "", privacy: .private))
        """)
      var quarantine = StateFileQuarantine()
      quarantine.quarantine(folder)
      guard quarantine.permitsWrite(to: folder), makeFolder(folder) else {
        return .refused("is unusable and could not be set aside")
      }
      return fresh(url, version: version, schema: schema, read)
    }
    switch inspect(url) {
    case .empty:
      return fresh(url, version: version, schema: schema, read)
    case .unusable(let reason, let detail):
      return recreate(reason, detail: detail)
    case .unverifiable(let error):
      return refuse(url, "cannot be checked", error: error)
    case .version(let found, let shape):
      if found > Int64(version) {
        return refuse(
          url,
          "is version \(found), newer than this Orbe understands (\(version)), and is "
            + "left untouched")
      }
      if found == Int64(version) {
        guard shape == expected else { return recreate("its tables differ from version \(found)") }
        return load(url, read, recreate: recreate)
      }
      let chain = (Int32(found)..<version).map { from in migrations.first { $0.from == from } }
      guard chain.allSatisfy({ $0 != nil }) else {
        return recreate("version \(found) has no migration to version \(version)")
      }
      if let failure = migrate(
        url, from: found, to: version, chain.compactMap { $0 }, expected: expected)
      {
        return refuse(url, failure.prefix, error: failure.error)
      }
      return load(url, read, recreate: recreate)
    }
  }

  private enum Inspection {
    case empty
    case version(Int64, shape: [String])
    case unusable(String, detail: String? = nil)
    case unverifiable(Error)
  }

  private static func inspect(_ url: URL) -> Inspection {
    do {
      let db = try SQLiteDatabase(url: url)
      if !db.isReadOnly { try db.exec("PRAGMA locking_mode = EXCLUSIVE") }
      let found = try firstColumn(db, "PRAGMA user_version") { $0.int64(at: 0) } ?? 0
      let check = try firstColumn(db, "PRAGMA quick_check") { $0.text(at: 0) }
      guard check == "ok" else { return .unusable("quick_check failed", detail: check) }
      let shape = try self.shape(db)
      if found > 0 { return .version(found, shape: shape) }
      return shape.isEmpty ? .empty : .unusable("version 0 with existing schema")
    } catch let error as SQLiteError where error.isBroken {
      return .unusable(error.logPublicSummary, detail: error.description)
    } catch {
      return .unverifiable(error)
    }
  }

  private static func shape(_ db: SQLiteDatabase) throws -> [String] {
    let objects = try db.select(
      """
      SELECT type, name, tbl_name FROM sqlite_master
      WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name
      """, []
    ) { (type: $0.text(at: 0) ?? "", name: $0.text(at: 1) ?? "", table: $0.text(at: 2) ?? "") }
    var shape: [String] = []
    for object in objects {
      shape.append([object.type, object.name, object.table].joined(separator: " "))
      switch object.type {
      case "table":
        shape += try lines(
          db, "SELECT 'table', wr, strict FROM pragma_table_list(?1) WHERE schema = 'main'",
          object.name)
        shape += try lines(
          db,
          """
          SELECT 'column', name, type, "notnull", dflt_value, pk, hidden
          FROM pragma_table_xinfo(?1) ORDER BY cid
          """, object.name)
        shape += try lines(
          db,
          """
          SELECT 'reference', id, seq, "table", "from", "to", on_update, on_delete, match
          FROM pragma_foreign_key_list(?1) ORDER BY id, seq
          """, object.name)
        shape += try lines(
          db,
          """
          SELECT 'constraint', l.origin, l."unique", i.seqno, i.name
          FROM pragma_index_list(?1) l JOIN pragma_index_info(l.name) i
          WHERE l.origin <> 'c' ORDER BY l.name, i.seqno
          """, object.name)
      case "index":
        shape += try lines(
          db,
          """
          SELECT 'index', "unique", partial FROM pragma_index_list(?1) WHERE name = ?2
          """, object.table, object.name)
        shape += try lines(
          db,
          """
          SELECT 'key', seqno, name, "desc", coll, "key" FROM pragma_index_xinfo(?1) ORDER BY seqno
          """, object.name)
      default: break
      }
    }
    return shape
  }

  private static func lines(_ db: SQLiteDatabase, _ sql: String, _ names: String...) throws
    -> [String]
  {
    try db.select(sql, names.map { .text($0) }) { s in
      (0..<s.columnCount).map { s.text(at: $0) ?? "" }.joined(separator: "\u{0}")
    }
  }

  private static func shape(ofSchema schema: String) throws -> [String] {
    let db = try SQLiteDatabase.memory()
    try db.exec(schema)
    return try shape(db)
  }

  private static func firstColumn<T>(
    _ db: SQLiteDatabase, _ sql: String, _ read: (SQLiteStatement) -> T?
  ) throws -> T? {
    let statement = try db.prepare(sql)
    return try statement.step() ? read(statement) : nil
  }

  private static func refuse<Contents>(_ url: URL, _ reason: String) -> Opening<Contents> {
    let folder = url.deletingLastPathComponent().lastPathComponent
    Log.state.error(
      """
      database \(folder, privacy: .public) not used, save disabled: \(reason, privacy: .public) \
      (\(url.path, privacy: .private))
      """)
    return .refused(reason)
  }

  private static func refuse<Contents>(
    _ url: URL, _ prefix: String, error: any Error
  ) -> Opening<Contents> {
    let folder = url.deletingLastPathComponent().lastPathComponent
    Log.state.error(
      """
      database \(folder, privacy: .public) not used, save disabled: \(prefix, privacy: .public): \
      \(Log.errorSummary(error), privacy: .public) (\(String(describing: error), privacy: .private)) \
      \(url.path, privacy: .private)
      """)
    return .refused("\(prefix): \(error)")
  }

  private static func load<Contents>(
    _ url: URL, _ read: (SQLiteDatabase) throws -> Contents,
    recreate: (String, String?) -> Opening<Contents>
  ) -> Opening<Contents> {
    let result: Result<Opened<Contents>, Error>
    do {
      let db = try connect(url)
      result = Result { Opened(database: db, contents: try read(db)) }
    } catch {
      return refuse(url, "cannot be opened (another Orbe may hold it)", error: error)
    }
    switch result {
    case .success(let opened): return .opened(opened)
    case .failure(let error as SQLiteError) where error.isBroken:
      return recreate(error.logPublicSummary, error.description)
    case .failure(let error): return refuse(url, "cannot be read", error: error)
    }
  }

  enum MigrationMismatch: LogPublicError, CustomStringConvertible {
    case foreignKeys(tables: String)
    case schema(version: Int32)

    var logPublicSummary: String {
      switch self {
      case .foreignKeys: "foreign keys are broken"
      case .schema(let version): "the tables differ from version \(version)"
      }
    }

    var description: String {
      switch self {
      case .foreignKeys(let tables): "\(logPublicSummary) in \(tables)"
      case .schema: logPublicSummary
      }
    }
  }

  private static func migrate(
    _ url: URL, from found: Int64, to version: Int32, _ chain: [Migration], expected: [String]
  ) -> (prefix: String, error: any Error)? {
    let db: SQLiteDatabase
    do {
      db = try connect(url)
      try db.exec("PRAGMA foreign_keys = OFF")
    } catch {
      return ("cannot be opened (another Orbe may hold it)", error)
    }
    do {
      try db.transaction {
        for migration in chain { try migration.run(db) }
        try db.exec("PRAGMA user_version = \(version)")
        let broken = try db.select("PRAGMA foreign_key_check", []) { $0.text(at: 0) ?? "" }
        guard broken.isEmpty else {
          let tables = Set(broken).sorted().joined(separator: ", ")
          throw MigrationMismatch.foreignKeys(tables: tables)
        }
        guard try shape(db) == expected else {
          throw MigrationMismatch.schema(version: version)
        }
      }
      return nil
    } catch {
      return ("cannot be migrated from version \(found)", error)
    }
  }

  private static func fresh<Contents>(
    _ url: URL, version: Int32, schema: String, _ read: (SQLiteDatabase) throws -> Contents
  ) -> Opening<Contents> {
    do {
      let db = try connect(url)
      try db.transaction {
        try db.exec(schema)
        try db.exec("PRAGMA user_version = \(version)")
      }
      return .opened(Opened(database: db, contents: try read(db)))
    } catch {
      return refuse(url, "cannot be made anew", error: error)
    }
  }

  private static func connect(_ url: URL) throws -> SQLiteDatabase {
    let db = try SQLiteDatabase(url: url)
    guard !db.isReadOnly else {
      throw SQLiteError(code: SQLITE_READONLY, message: "the database is read-only")
    }
    try db.exec(
      """
      PRAGMA locking_mode = EXCLUSIVE; PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;
      PRAGMA foreign_keys = ON; BEGIN EXCLUSIVE; COMMIT
      """)
    return db
  }

  private static func makeFolder(_ folder: URL) -> Bool {
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      return true
    } catch {
      Log.state.error(
        """
        cannot create database folder \(folder.lastPathComponent, privacy: .public), save disabled: \
        \(Log.errorSummary(error), privacy: .public) (\(String(describing: error), privacy: .private)) \
        \(folder.path, privacy: .private)
        """)
      return false
    }
  }
}
