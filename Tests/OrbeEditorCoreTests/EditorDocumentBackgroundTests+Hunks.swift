import Foundation
import XCTest

@testable import OrbeEditorCore

extension EditorDocumentBackgroundTests {
  func testHunksAreAnnouncedOnlyWhenTheirValuesChange() throws {
    let (document, surface) = try open("n.txt", "a\nb\nc\n")
    document.baseline = "a\nx\nc\n"
    XCTAssertTrue(document.waitUntilCaughtUp())
    var changes: [EditorDocument.HunksChange] = []
    document.onHunksChange = { changes.append($0) }
    surface.replace(NSRange(location: 2, length: 0), with: "z")
    XCTAssertEqual(changes, [], "行の数を変えない打鍵では知らせない")
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(changes, [.arrived], "変更行の中の打鍵は値を変えないので、届いたことだけを知らせる")
    surface.replace(NSRange(location: 0, length: 0), with: "\n")
    XCTAssertEqual(changes, [.arrived, .changed], "行の数を変える打鍵では、ずらしたハンクを知らせる")
    XCTAssertTrue(document.waitUntilCaughtUp())
  }

  func testBaselineAndUTF8EqualDistinguishNFCAndNFD() throws {
    let nfc = "caf\u{E9}\n"
    let nfd = "cafe\u{301}\n"
    XCTAssertEqual(nfc, nfd, "前提: String.== は正準等価で true")
    XCTAssertFalse(nfc.utf8Equals(nfd))
    XCTAssertTrue(nfc.utf8Equals(nfc))
    XCTAssertTrue(utf8Equal(Optional(nfc), Optional("caf\u{E9}\n")))
    XCTAssertFalse(utf8Equal(Optional(nfc), Optional(nfd)))
    XCTAssertFalse(utf8Equal(String??.some(nfc), String??.some(nfd)))
    XCTAssertFalse(utf8Equal(String??.none, String??.some(nil)))
    let units = Array(nfd.utf16)
    let bridgedNFD = NSString(characters: units, length: units.count) as String
    XCTAssertFalse(bridgedNFD.isContiguousUTF8)
    XCTAssertFalse(nfc.utf8Equals(bridgedNFD))
    XCTAssertFalse(bridgedNFD.utf8Equals(nfc))
    XCTAssertTrue(nfd.utf8Equals(bridgedNFD))
    XCTAssertTrue(bridgedNFD.utf8Equals(nfd))

    let (document, _) = try open("nfc.txt", nfd)
    document.baseline = nfc
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(document.hunks.count, 1)
    XCTAssertTrue(utf8Equal(document.hunksBase(for: .marks), nfc))

    var changes: [EditorDocument.HunksChange] = []
    document.onHunksChange = { changes.append($0) }
    document.baseline = nfd
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(document.hunks, [])
    XCTAssertTrue(utf8Equal(document.hunksBase(for: .marks), nfd))
    XCTAssertEqual(changes, [.changed])
  }

  func testAResultForAnotherPurposeIsAnnouncedAsAChangeEvenWithTheSameHunks() throws {
    let (document, _) = try open("same.txt", "a\nb\n")
    document.baseline = "a\nb\n"
    XCTAssertTrue(document.waitUntilCaughtUp())
    var changes: [EditorDocument.HunksChange] = []
    document.onHunksChange = { changes.append($0) }
    document.comparisonPurpose = .diff
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(changes, [.changed])
    XCTAssertEqual(document.hunks, [])
    XCTAssertEqual(document.hunksBase(for: .diff), "a\nb\n")
  }
}
