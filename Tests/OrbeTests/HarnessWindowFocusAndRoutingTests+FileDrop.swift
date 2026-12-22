import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス面へのファイルドロップの受理・焦点・挿入の契約を守る。
///
/// 壊れると何が起きるか。落とした後の打鍵が入力欄へ届かない。書きかけの下書きが消える。見えていない入力欄へパスが入る。
extension HarnessWindowFocusAndRoutingTests {
  func testFileDropInsertsPathsAtCaretAndLandsOnComposer() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (window, stream, host) = (env.window, env.stream, env.body.hostView)
    defer {
      Support.shutdownAll(env.wc.harnessHubRegistry)
      env.wc.finalizeHarnessForTermination()
    }
    let composer = try awaitMountedComposer(stream: stream, window: window)
    window.makeFirstResponder(composer)
    composer.insertText("前後", replacementRange: NSRange(location: NSNotFound, length: 0))
    nextTurn()
    composer.setSelectedRange(NSRange(location: 0, length: 1))
    window.makeFirstResponder(host)
    let frontCount = window.bringToFrontCount

    let cwd = URL(fileURLWithPath: env.hub.cwd)
    let drag = fileDrag([cwd.appendingPathComponent("a.md"), cwd.appendingPathComponent("b c.md")])
    XCTAssertEqual(host.fileDropView.draggingEntered(drag), .copy)
    XCTAssertTrue(showsDropIndicator(host))
    XCTAssertTrue(host.fileDropView.performDragOperation(drag))

    XCTAssertFalse(showsDropIndicator(host))
    XCTAssertEqual(composer.string, "前a.md \"b c.md\"後", "選択中の文字を消さず、その直後へ入れる")
    XCTAssertEqual(stream.composer.draft, composer.string)
    XCTAssertTrue(window.firstResponder === composer)
    XCTAssertEqual(window.bringToFrontCount, frontCount + 1)
    XCTAssertFalse(env.hub.hasRunningTurn, "送信しない")

    nextTurn()
    composer.undoManager?.undo()
    XCTAssertEqual(composer.string, "前後", "挿入した分だけを取り消す")
  }

  func testFileDropIsRefusedWhileComposerIsCoveredOrHidden() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, stream, host) = (env.wc, env.window, env.stream, env.body.hostView)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let composer = try awaitMountedComposer(stream: stream, window: window)
    let drag = fileDrag([URL(fileURLWithPath: env.hub.cwd).appendingPathComponent("a.md")])
    let assertRefused = { (reason: String) in
      XCTAssertEqual(host.fileDropView.draggingUpdated(drag), [], reason)
      XCTAssertFalse(self.showsDropIndicator(host), reason)
      XCTAssertFalse(host.fileDropView.performDragOperation(drag), reason)
      XCTAssertEqual(stream.composer.draft, "", reason)
    }
    XCTAssertEqual(host.fileDropView.draggingEntered(drag), .copy, "前提: 受けられる")
    XCTAssertEqual(
      host.fileDropView.draggingUpdated(fileDrag([], operations: .move)), [], "コピーできないドラッグ")

    wc.showHelp()
    assertRefused("オーバーレイ表示中")
    wc.dismissHelp()

    let sheet = NSWindow()
    window.beginSheet(sheet)
    assertRefused("シート表示中")
    window.endSheet(sheet, returnCode: .cancel)

    wc.select(.tab(wc.current.tabs[0]))
    assertRefused("背面のタブ")
    wc.select(.tab(env.tab))
    flush(window)
    XCTAssertEqual(host.fileDropView.draggingUpdated(drag), .copy, "覆いが外れれば受ける")

    env.hub.submitHuman(try makeSingleChoiceAskLine())
    pumpMain(until: { stream.hasActiveInquiry }, timeout: Support.timeout, "問い合わせ到着")
    XCTAssertFalse(stream.showsComposerInput, "前提: 確認カード単体")
    assertRefused("確認カード単体")
    XCTAssertEqual(composer.string, "")
  }

  /// 中身を差し替えても受け口が最前面に残り、ファイル以外のドラッグとクリックは下へ通す。
  func testFileDropViewStaysInFrontWithoutInterceptingOtherInput() throws {
    let host = HarnessTabHostView()
    host.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
    let content = NSView()
    host.setContent(content)
    XCTAssertTrue(host.subviews.last === host.fileDropView)
    XCTAssertEqual(host.fileDropView.registeredDraggedTypes, [.fileURL])
    XCTAssertTrue(host.hitTest(NSPoint(x: 100, y: 50)) === content)
  }

  private func fileDrag(
    _ urls: [URL], operations: NSDragOperation = [.copy, .move]
  ) -> FakeDraggingInfo {
    let pasteboard = NSPasteboard.withUniqueName()
    pasteboard.writeObjects(urls.map { $0 as NSURL })
    return FakeDraggingInfo(at: .zero, pasteboard: pasteboard, operations: operations)
  }

  private func showsDropIndicator(_ host: HarnessTabHostView) -> Bool {
    host.fileDropView.subviews.contains { !$0.isHidden }
  }
}
