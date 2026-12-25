import Foundation
import SQLite3

/// SQLite が返した失敗。
struct SQLiteError: Error, CustomStringConvertible {
  /// 拡張結果コード。
  let code: Int32
  let message: String

  /// 主結果コード（拡張結果コードの下位 8 ビット）。
  var primaryCode: Int32 { code & 0xFF }

  var description: String { "SQLite \(code): \(message)" }

  /// DB でない・壊れている（待っても直らない）。
  var isBroken: Bool { primaryCode == SQLITE_NOTADB || primaryCode == SQLITE_CORRUPT }
}

/// 束縛する値。
enum SQLiteValue: Equatable {
  case integer(Int64)
  case text(String)
  case null
}

/// SQLite の接続。解放で閉じる。同時に使うスレッドは 1 つだけ。裏のスレッドで開いて、main へ渡してよい。
final class SQLiteDatabase {
  fileprivate let handle: OpaquePointer

  /// 読み書きで開き、無ければ作る。読み取りしか許されないファイルは黙って読み取り専用で開くので、`isReadOnly` で見る。
  convenience init(url: URL) throws {
    try self.init(path: url.path)
  }

  /// メモリだけの空の DB を開く。閉じれば消える。
  static func memory() throws -> SQLiteDatabase {
    try SQLiteDatabase(path: ":memory:")
  }

  private init(path: String) throws {
    var db: OpaquePointer?
    let rc = sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
    guard rc == SQLITE_OK, let db else {
      let message =
        db.map { String(cString: sqlite3_errmsg($0)) } ?? String(cString: sqlite3_errstr(rc))
      sqlite3_close(db)
      throw SQLiteError(code: rc, message: message)
    }
    sqlite3_extended_result_codes(db, 1)
    handle = db
  }

  deinit {
    sqlite3_close(handle)
  }

  var isReadOnly: Bool { sqlite3_db_readonly(handle, "main") == 1 }

  /// 行を返さない文（複数可）を流す。
  func exec(_ sql: String) throws {
    let rc = sqlite3_exec(handle, sql, nil, nil, nil)
    guard rc == SQLITE_OK else { throw failure(rc) }
  }

  func prepare(_ sql: String) throws -> SQLiteStatement {
    var statement: OpaquePointer?
    let rc = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
    guard rc == SQLITE_OK else {
      sqlite3_finalize(statement)
      throw failure(rc)
    }
    guard let statement else {
      throw SQLiteError(code: SQLITE_MISUSE, message: "no statement in: \(sql)")
    }
    return SQLiteStatement(database: self, handle: statement)
  }

  /// `BEGIN IMMEDIATE` で始め、`body` が戻れば確定する。`body` が投げるか確定に失敗すれば巻き戻して投げる
  /// （SQLite が自分で巻き戻した後は自動確定に戻っているので、何もせず投げる）。入れ子にはできない。
  func transaction<T>(_ body: () throws -> T) throws -> T {
    try exec("BEGIN IMMEDIATE")
    do {
      let result = try body()
      try exec("COMMIT")
      return result
    } catch {
      if sqlite3_get_autocommit(handle) == 0 { try? exec("ROLLBACK") }
      throw error
    }
  }

  func withoutSaving<T>(_ body: () throws -> T) throws -> T {
    try exec("PRAGMA cache_spill = OFF")
    defer { try? exec("PRAGMA cache_spill = ON") }
    try exec("BEGIN IMMEDIATE")
    defer { if sqlite3_get_autocommit(handle) == 0 { try? exec("ROLLBACK") } }
    return try body()
  }

  fileprivate func failure(_ rc: Int32) -> SQLiteError {
    SQLiteError(code: rc, message: String(cString: sqlite3_errmsg(handle)))
  }
}

/// 準備済みの文。接続を強参照で持つので、文より先に接続が閉じることはない。解放で finalize する。
final class SQLiteStatement {
  private let database: SQLiteDatabase
  private let handle: OpaquePointer

  fileprivate init(database: SQLiteDatabase, handle: OpaquePointer) {
    self.database = database
    self.handle = handle
  }

  deinit {
    sqlite3_finalize(handle)
  }

  /// `values` を 1 番目の引数から順に束縛する。
  func bind(_ values: [SQLiteValue]) throws {
    for (offset, value) in values.enumerated() {
      let index = Int32(offset + 1)
      let rc: Int32
      switch value {
      case .integer(let int): rc = sqlite3_bind_int64(handle, index, int)
      case .text(let text):
        let length = Int32(text.utf8.count)
        rc = text.withCString { sqlite3_bind_text(handle, index, $0, length, sqliteTransient) }
      case .null: rc = sqlite3_bind_null(handle, index)
      }
      guard rc == SQLITE_OK else { throw database.failure(rc) }
    }
  }

  /// 行があれば true、終わりなら false。
  func step() throws -> Bool {
    switch sqlite3_step(handle) {
    case SQLITE_ROW: return true
    case SQLITE_DONE: return false
    case let rc: throw database.failure(rc)
    }
  }

  /// 結果の列の数。
  var columnCount: Int { Int(sqlite3_column_count(handle)) }

  func int64(at column: Int) -> Int64 {
    sqlite3_column_int64(handle, Int32(column))
  }

  func text(at column: Int) -> String? {
    guard let bytes = sqlite3_column_text(handle, Int32(column)) else { return nil }
    let count = Int(sqlite3_column_bytes(handle, Int32(column)))
    return String(validating: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
  }

  /// `BLOB` の値。空の値も、nil ではなく空の `Data` で返す。
  func data(at column: Int) -> Data? {
    guard !isNull(at: column) else { return nil }
    guard let bytes = sqlite3_column_blob(handle, Int32(column)) else { return Data() }
    return Data(bytes: bytes, count: Int(sqlite3_column_bytes(handle, Int32(column))))
  }

  func isNull(at column: Int) -> Bool {
    sqlite3_column_type(handle, Int32(column)) == SQLITE_NULL
  }
}

/// `SQLITE_TRANSIENT`（C のマクロなので Swift から見えない）。束縛した文字列を SQLite に複写させる。
private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

extension SQLiteDatabase {
  /// 行を返さない文を 1 つ流す。
  func run(_ sql: String, _ values: [SQLiteValue]) throws {
    let statement = try prepare(sql)
    try statement.bind(values)
    while try statement.step() {}
  }

  /// 行ごとに `row` で読む。
  func select<T>(
    _ sql: String, _ values: [SQLiteValue], _ row: (SQLiteStatement) throws -> T
  ) throws -> [T] {
    let statement = try prepare(sql)
    try statement.bind(values)
    var rows: [T] = []
    while try statement.step() { rows.append(try row(statement)) }
    return rows
  }
}

extension SQLiteStatement {
  func int(at column: Int) -> Int { Int(int64(at: column)) }

  func optionalInt64(at column: Int) -> Int64? {
    isNull(at: column) ? nil : int64(at: column)
  }

  func date(at column: Int) -> Date { Date(millisSince1970: int64(at: column)) }

  func optionalDate(at column: Int) -> Date? {
    optionalInt64(at: column).map(Date.init(millisSince1970:))
  }

  func uuid(at column: Int) -> UUID? { UUID(canonical: text(at: column)) }
}

extension SQLiteValue {
  static func optional(_ text: String?) -> SQLiteValue { text.map(SQLiteValue.text) ?? .null }

  static func optional(_ int: Int?) -> SQLiteValue { int.map { .integer(Int64($0)) } ?? .null }

  static func optional(_ date: Date?) -> SQLiteValue { date.map(SQLiteValue.date) ?? .null }

  static func optional(_ uuid: UUID?) -> SQLiteValue { uuid.map(SQLiteValue.uuid) ?? .null }

  static func bool(_ flag: Bool) -> SQLiteValue { .integer(flag ? 1 : 0) }

  static func date(_ date: Date) -> SQLiteValue { .integer(date.millisSince1970) }

  static func uuid(_ uuid: UUID) -> SQLiteValue { .text(uuid.uuidString) }
}

/// DB に書く `Date` は、1970 年からのミリ秒の整数。
extension Date {
  init(millisSince1970 millis: Int64) {
    self.init(timeIntervalSince1970: Double(millis) / 1000)
  }

  var millisSince1970: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
}

extension UUID {
  /// DB に書く形（大文字）の文字列だけを読む。
  init?(canonical raw: String?) {
    guard let raw, let uuid = UUID(uuidString: raw), raw == uuid.uuidString else { return nil }
    self = uuid
  }
}
