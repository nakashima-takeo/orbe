import OrbeTestSupport
import XCTest

@testable import Orbe

extension StateDatabaseTests {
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
