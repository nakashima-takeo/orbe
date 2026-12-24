import OrbeTestSupport
import XCTest

@testable import Orbe

/// 空き容量が無いときの開き方。
///
/// 壊れると何が起きるか: 空き容量を使い切ったまま強制終了すると、次の起動で、健全な DB の中身が空に見える。
extension StateDatabaseTests {
  /// 強制終了では、確定した変更が、本体へ書き戻されずに付属ファイルに残る。
  func testChangesLeftByACrashAreReadOnAFullDisk() throws {
    func open(_ folder: URL) throws -> SQLiteDatabase {
      try XCTUnwrap(
        StateDatabase.open(
          folder: folder, version: 1, schema: "CREATE TABLE item (name TEXT NOT NULL)"
        ) { _ in () }.opened?.database)
    }
    let insert = "INSERT INTO item VALUES ('a')"
    let running = TestScratch.caseDir.appendingPathComponent("running")
    let crashed = TestScratch.caseDir.appendingPathComponent("crashed")
    let database = try open(running)
    try database.exec(insert)
    try withExtendedLifetime(database) {
      try FileManager.default.copyItem(at: running, to: crashed)
    }

    try withFullDisk(in: crashed) {
      let database = try open(crashed)

      XCTAssertEqual(try database.select("SELECT name FROM item", []) { $0.text(at: 0) }, ["a"])
      XCTAssertThrowsError(try database.exec(insert), "前提: 空き容量が無い")
    }
  }
}
