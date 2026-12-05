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
}
