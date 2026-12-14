import Foundation
import XCTest

@testable import OrbeEditorCore

extension EditorDocumentBackgroundTests {
  /// ハンクの知らせは値が変わったときだけ出る——行の数を変えない打鍵では出さず、行の数を変える打鍵では「変わった」を
  /// 出す。値の同じ結果が届いて追いついたときは「追いついた」だけを出す。
  ///
  /// 壊れると何が起きるか。差分を出している間、字を打つたびに差分が縦の並びの全体を導き直し、大きな差分で打鍵が重くなる。
  /// 「追いついた」が出なければ、Files で開いている文書の差分を開いても最初の変更へ送られない。
  func testHunksAreAnnouncedOnlyWhenTheirValuesChange() throws {
    let (document, surface) = try open("n.txt", "a\nb\nc\n")
    document.baseline = "a\nx\nc\n"
    XCTAssertTrue(document.waitUntilCaughtUp())
    var changes: [EditorDocument.HunksChange] = []
    document.onHunksChange = { changes.append($0) }
    surface.replace(NSRange(location: 2, length: 0), with: "z")
    XCTAssertEqual(changes, [], "行の数を変えない打鍵では知らせない")
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(changes, [.caughtUp], "変更行の中の打鍵は値を変えないので、追いついたことだけを知らせる")
    surface.replace(NSRange(location: 0, length: 0), with: "\n")
    XCTAssertEqual(changes, [.caughtUp, .changed], "行の数を変える打鍵では、ずらしたハンクを知らせる")
    XCTAssertTrue(document.waitUntilCaughtUp())
  }

  /// `utf8Equals` / `utf8Equal` と `EditorDocument.baseline` は NFC と NFD を UTF-8 バイト列で厳密に区別する。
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
    // 非連続 NSString ブリッジ経由でも UTF-8 厳密比較が成立する。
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
    XCTAssertTrue(utf8Equal(document.hunksBase, nfc))

    var changes: [EditorDocument.HunksChange] = []
    document.onHunksChange = { changes.append($0) }
    document.baseline = nfd
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(document.hunks, [])
    XCTAssertTrue(utf8Equal(document.hunksBase, nfd))
    XCTAssertEqual(changes, [.changed])
  }
}
