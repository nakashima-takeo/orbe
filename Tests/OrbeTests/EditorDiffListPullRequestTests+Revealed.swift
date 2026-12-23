import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 並びより先に画面が受けるキー c でも、見せたファイルを画面の同じ所に保つのを終える。壊れると、c を押した後も、
/// 読んでいる所が前に見せたファイルに合わせて動く。
extension EditorDiffListPullRequestTests {
  func testCommentKeyForgetsTheRevealedFileEvenWhenNoDraftOpens() throws {
    let hooks = try key("src/agent/StateHooks.swift")
    let readme = try key("README.md")
    list.followMarks { _ in false }
    pumpMain(
      until: {
        self.list.diff(of: hooks)?.content == .ready
          && self.list.diff(of: hooks)?.comments?.isSettled == true
      }, "前提: StateHooks.swift の差分とコメント層が揃う")
    let diff = try XCTUnwrap(list.diff(of: hooks))
    let surface = try XCTUnwrap(diff.newSurface)
    let text = try XCTUnwrap(diff.newRevision?.text ?? diff.document?.text)
    scene.pane.focusDiff(surface)
    // 1 つのまとまりに収まらない選択には、欄を開けない。
    surface.selectedRange = NSRange(location: 0, length: text.length)
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.scroll(toSection: AnyHashable(readme))
    stack.place.flush()
    XCTAssertEqual(stack.anchorSection, AnyHashable(readme), "前提: README.md を見せた")
    XCTAssertNotEqual(stack.visibleSections.first, AnyHashable(readme), "前提: 上端は別の区画")

    XCTAssertTrue(scene.pane.handleCommentKey(.key("c", [])))
    XCTAssertTrue(stack.isBodyPrimary, "前提: 欄は開かない")
    XCTAssertEqual(stack.anchorSection, stack.visibleSections.first)
  }
}
