import OrbeTestSupport
import XCTest

@testable import Orbe

final class SQLiteDatabaseTests: OrbeTestCase {
  private func openDatabase() throws -> SQLiteDatabase {
    try SQLiteDatabase(url: TestScratch.caseDir.appendingPathComponent("test.sqlite"))
  }

  private func count(_ db: SQLiteDatabase, _ table: String) throws -> Int64 {
    let statement = try db.prepare("SELECT count(*) FROM \(table)")
    XCTAssertTrue(try statement.step())
    return statement.int64(at: 0)
  }

  func testBoundValuesReadBackUnchanged() throws {
    let db = try openDatabase()
    try db.exec("CREATE TABLE value (i INTEGER, t TEXT, n TEXT)")
    let text = "日本語と絵文字🙂を含む {\"json\": \"本文\"}"

    let insert = try db.prepare("INSERT INTO value VALUES (?, ?, ?)")
    try insert.bind([.integer(Int64.max), .text(text), .null])
    XCTAssertFalse(try insert.step())

    let select = try db.prepare("SELECT i, t, n FROM value")
    XCTAssertTrue(try select.step())
    XCTAssertEqual(select.int64(at: 0), Int64.max)
    XCTAssertEqual(select.text(at: 1), text, "多バイトの文字列が欠けず化けずに戻る")
    XCTAssertTrue(select.isNull(at: 2))
    XCTAssertFalse(try select.step(), "行は 1 つだけ")
  }

  func testLeadingUTF8BomRoundTripsUnchanged() throws {
    let db = try openDatabase()
    try db.exec("CREATE TABLE bom (t TEXT)")
    for sample in ["\u{FEFF}", "\u{FEFF}hello"] {
      try db.run("DELETE FROM bom", [])
      try db.run("INSERT INTO bom VALUES (?)", [.text(sample)])
      let rows = try db.select("SELECT t FROM bom", []) { $0.text(at: 0) }
      XCTAssertEqual(rows.count, 1)
      let restored = try XCTUnwrap(rows[0])
      XCTAssertEqual(Array(restored.utf8), Array(sample.utf8), "先頭 BOM を剥離しない")
    }
  }

  func testFailingTransactionLeavesNothingWritten() throws {
    let db = try openDatabase()
    try db.exec("CREATE TABLE item (name TEXT UNIQUE)")

    XCTAssertThrowsError(
      try db.transaction {
        for name in ["a", "b", "a"] {
          let insert = try db.prepare("INSERT INTO item VALUES (?)")
          try insert.bind([.text(name)])
          _ = try insert.step()
        }
      })

    XCTAssertEqual(try count(db, "item"), 0, "失敗より前の行も巻き戻る")
  }
}
