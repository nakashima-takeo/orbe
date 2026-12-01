import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR の画面の本体——diff が無ければ概要を出す。
///
/// 壊れると何が起きるか: 変更ファイルが 0 件の PR を開くと本体が空白のままで、読み込み中か壊れているかの見分けが付かない。
@MainActor
final class EditorEmptyViewTests: OrbeTestCase {
  /// 中身が読めて変更ファイルが無い PR の画面も、本体を空白のままにせず、概要を出す（姿は flow `editor_pr` の `no_files` が
  /// 撮る）。
  func testAPullRequestWithoutChangedFilesShowsTheOverview() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(.noFiles, queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    let pane = scene.pane
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.borderless],
        backing: .buffered, defer: false))
    window.contentView = pane
    pane.layoutSubtreeIfNeeded()
    pumpMain(until: { scene.isReady }, "PR の中身が揃う")
    pane.layoutSubtreeIfNeeded()
    guard case .overview = pane.body else { return XCTFail("本体は概要") }
    XCTAssertTrue(pane.faceHost.isHidden, "文字だけの器は出さない")
    XCTAssertFalse(pane.overviewHost.isHidden)
    pumpMain(until: { (try? self.isBlank(pane.overviewHost)) == false }, "本体に概要が出る")
  }

  /// `view` が何も描かない（全画素が透明）。本体の地が透明であることに依る（地を塗れば、文の有無を見分けられない）。
  private func isBlank(_ view: NSView) throws -> Bool {
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let data = try XCTUnwrap(rep.bitmapData)
    return !(0..<(rep.bytesPerRow * rep.pixelsHigh)).contains { data[$0] != 0 }
  }
}
