import XCTest

final class TtyDumpHarnessTests: OrbeTestCase {
  func testReadWaitsForAllBytesAcrossLines() {
    var reader = TtyDumpHexReader()
    reader.update("GOT 1b.")
    XCTAssertNil(reader.consume(bytes: 3))

    reader.update("GOT 1b.\nGOT 5b41.")
    XCTAssertEqual(reader.consume(bytes: 3), "1b5b41")
    XCTAssertNil(reader.consumeAvailable())
  }

  func testConsecutiveReadsPreserveTheRestOfTheLine() {
    var reader = TtyDumpHexReader()
    reader.update("GOT 1b5b4f1b5b49.")
    XCTAssertEqual(reader.consume(bytes: 3), "1b5b4f")
    XCTAssertEqual(reader.consume(bytes: 3), "1b5b49")
    XCTAssertNil(reader.consume(bytes: 1))
  }

  func testFixedAndAvailableReadsShareOnePositionAcrossScreenUpdates() {
    var reader = TtyDumpHexReader()
    reader.update("GOT 6162.\nGOT 63.")
    XCTAssertEqual(reader.consume(bytes: 1), "61")
    XCTAssertEqual(reader.consumeAvailable(), "6263")

    reader.update("GOT 6162.\nGOT 63.\nGOT 64.")
    XCTAssertEqual(reader.consume(bytes: 1), "64")
    XCTAssertNil(reader.consumeAvailable())
  }

  func testNoBytesAreAvailableUntilTheLineTerminatorArrives() {
    var reader = TtyDumpHexReader()
    reader.update("GOT 1b5")
    XCTAssertNil(reader.consume(bytes: 1))
    XCTAssertNil(reader.consumeAvailable())

    reader.update("GOT 1b5b41")
    XCTAssertNil(reader.consumeAvailable())
    reader.update("GOT 1b5b41.")
    XCTAssertEqual(reader.consume(bytes: 3), "1b5b41")
  }

  func testOnlyCompleteHexBytesContributeToTheStream() {
    var reader = TtyDumpHexReader()
    reader.update("GOT 1b5.\nGOT zz.\nGOT 41.")
    XCTAssertEqual(reader.consumeAvailable(), "41")
  }

  func testReadyAndArmedRequireExactLines() {
    var reader = TtyDumpHexReader()
    reader.update("NOTREADY\nREADY.\nDISARMED\nARMED.")
    XCTAssertFalse(reader.isReady)
    XCTAssertFalse(reader.isArmed)

    reader.update("READY\r\nARM")
    XCTAssertTrue(reader.isReady)
    XCTAssertFalse(reader.isArmed)
    reader.update("READY\r\nARMED")
    XCTAssertTrue(reader.isArmed)
  }

  func testUnexpectedRequiresATerminatedHexPayload() {
    var reader = TtyDumpHexReader()
    reader.update("READY\nUNEXPECTED 1b\nUNEXPECTED 1.\nUNEXPECTED zz.\nNOTUNEXPECTED 1b.")
    XCTAssertFalse(reader.hasUnexpected)

    reader.update("READY\nUNEXPECTED 1b.")
    XCTAssertTrue(reader.hasUnexpected)
  }
}
