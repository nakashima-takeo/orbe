import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス面へのファイルドロップの受理・焦点・挿入の契約を守る。
///
/// 壊れると何が起きるか。落とした後の打鍵が入力欄へ届かない。書きかけの下書きが消える。見えていない入力欄へパスが入る。
/// 受けられないのに枠が出る。面の一部で受けられない。直前の文字とつながり、実在しないパスになる。
extension HarnessWindowFocusAndRoutingTests {
  /// 別のアプリが前面で、焦点がハーネス面の外にあっても受け、落とした後はそのまま続きを打てる。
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
    window.makeFirstResponder(nil)
    window.isKey = false
    XCTAssertFalse(host.focusIsInside, "前提: 焦点が面の外にある")
    let frontCount = window.bringToFrontCount

    let cwd = URL(fileURLWithPath: env.hub.cwd)
    let drag = fileDrag([cwd.appendingPathComponent("a.md"), cwd.appendingPathComponent("b c.md")])
    XCTAssertEqual(host.fileDropView.draggingEntered(drag), .copy)
    XCTAssertTrue(showsDropIndicator(host))
    host.fileDropView.draggingExited(drag)
    XCTAssertFalse(showsDropIndicator(host), "面から出たら枠を消す")
    XCTAssertEqual(host.fileDropView.draggingEntered(drag), .copy)
    XCTAssertTrue(host.fileDropView.performDragOperation(drag))

    XCTAssertFalse(showsDropIndicator(host))
    XCTAssertEqual(composer.string, "前 a.md \"b c.md\"後", "選択中の文字を消さず、その直後へ入れる")
    XCTAssertEqual(stream.composer.draft, composer.string, "下書きに残り、送信しない")
    XCTAssertTrue(window.firstResponder === composer)
    XCTAssertEqual(window.bringToFrontCount, frontCount + 1)

    nextTurn()
    composer.undoManager?.undo()
    XCTAssertEqual(composer.string, "前後", "挿入した分だけを取り消す")
  }

  /// 直前が空白・改行以外の文字のときだけ区切り、続けて落としても 1 本ずつのパスとして読める。
  func testFileDropSeparatesPathFromPrecedingText() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (window, stream, host) = (env.window, env.stream, env.body.hostView)
    defer {
      Support.shutdownAll(env.wc.harnessHubRegistry)
      env.wc.finalizeHarnessForTermination()
    }
    let composer = try awaitMountedComposer(stream: stream, window: window)
    let cwd = URL(fileURLWithPath: env.hub.cwd)
    let first = fileDrag([cwd.appendingPathComponent("docs/a.md")])
    let second = fileDrag([cwd.appendingPathComponent("src/b.swift")])

    for (before, expected) in [
      ("", "docs/a.md src/b.swift"),
      ("確認", "確認 docs/a.md src/b.swift"),
      ("確認 ", "確認 docs/a.md src/b.swift"),
      ("確認\u{3000}", "確認\u{3000}docs/a.md src/b.swift"),
      ("確認\n", "確認\ndocs/a.md src/b.swift"),
    ] {
      composer.insertText(
        before, replacementRange: NSRange(composer.string.startIndex..., in: composer.string))
      nextTurn()
      XCTAssertTrue(host.fileDropView.performDragOperation(first))
      XCTAssertTrue(host.fileDropView.performDragOperation(second))
      XCTAssertEqual(composer.string, expected, "直前: \(before.debugDescription)")
      XCTAssertEqual(stream.composer.draft, expected)
    }
  }

  func testFileDropIsRefusedWhileComposerIsCoveredOrNotEditable() throws {
    let (wc, window) = try makeWindowController(dir: TestScratch.caseDir.path)
    defer { wc.finalizeHarnessForTermination() }
    let tab = try openUnconnectedHarnessTab(in: wc, dir: TestScratch.caseDir.path)
    let body = try XCTUnwrap(tab.harnessBody)
    let host = body.hostView
    let stream = try XCTUnwrap(host.streamModel)
    _ = try awaitMountedComposer(stream: stream, window: window)
    let drag = fileDrag([TestScratch.caseDir.appendingPathComponent("a.md")])
    XCTAssertEqual(host.fileDropView.draggingEntered(drag), .copy, "前提: ドラフトは受ける")
    XCTAssertEqual(
      host.fileDropView.draggingUpdated(fileDrag([], operations: .move)), [], "コピーできないドラッグ")

    wc.showHelp()
    assertFileDropRefused(drag, host: host, stream: stream, "オーバーレイ表示中")
    wc.dismissHelp()

    let sheet = NSWindow()
    window.beginSheet(sheet)
    assertFileDropRefused(drag, host: host, stream: stream, "シート表示中")
    window.endSheet(sheet, returnCode: .cancel)

    wc.select(.tab(wc.current.tabs[0]))
    assertFileDropRefused(drag, host: host, stream: stream, "背面のタブ")
    wc.select(.tab(tab))
    flush(window)
    XCTAssertEqual(host.fileDropView.draggingUpdated(drag), .copy, "覆いが外れれば受ける")

    let connectGate = AsyncGate()
    defer { connectGate.release() }
    body.beginConnectTask(pendingFirstInput: .composer("最初の依頼")) { _ in
      Task { _ = await connectGate.wait(resumeOnCancel: true) }
    }
    flush(window)
    XCTAssertNotNil(stream.focusCoordinator.composerTextView?.window, "前提: 入力欄は見えている")
    assertFileDropRefused(drag, host: host, stream: stream, "初回接続中")
  }

  /// 確認待ち中は、確認カード単体では受けず、最小入力欄が出ていれば確認カードに焦点があっても入力欄へ入れる。
  func testFileDropDuringInquiryIsAcceptedOnlyWithMinimalComposer() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (window, stream, host) = (env.window, env.stream, env.body.hostView)
    defer {
      Support.shutdownAll(env.wc.harnessHubRegistry)
      env.wc.finalizeHarnessForTermination()
    }
    let drag = fileDrag([URL(fileURLWithPath: env.hub.cwd).appendingPathComponent("a.md")])
    env.hub.submitHuman(try makeSingleChoiceAskLine())
    pumpMain(until: { stream.hasActiveInquiry }, timeout: Support.timeout, "問い合わせ到着")
    XCTAssertFalse(stream.showsComposerInput, "前提: 確認カード単体")
    assertFileDropRefused(drag, host: host, stream: stream, "確認カード単体")

    expandMinimalComposerDuringInquiry("下書き", stream: stream)
    let composer = try awaitComposerLanding(stream: stream, window: window, "最小入力欄へ着地する")
    composer.setSelectedRange(NSRange(location: 3, length: 0))
    window.makeFirstResponder(try awaitMountedDockFocus(stream: stream, window: window))
    XCTAssertEqual(host.fileDropView.draggingEntered(drag), .copy)
    XCTAssertTrue(host.fileDropView.performDragOperation(drag))
    XCTAssertEqual(composer.string, "下書き a.md")
    XCTAssertTrue(window.firstResponder === composer)
  }

  /// 中身を差し替えても受け口が全面の最前面に残り、ファイル以外のドラッグとクリックは下へ通す。
  func testFileDropViewCoversFaceInFrontWithoutInterceptingOtherInput() throws {
    let host = HarnessTabHostView()
    host.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
    let content = NSView()
    host.setContent(content)
    XCTAssertTrue(host.subviews.last === host.fileDropView)
    XCTAssertEqual(host.fileDropView.frame, host.bounds)
    XCTAssertEqual(host.fileDropView.registeredDraggedTypes, [.fileURL])
    XCTAssertTrue(host.hitTest(NSPoint(x: 100, y: 50)) === content)
  }

  private func assertFileDropRefused(
    _ drag: FakeDraggingInfo, host: HarnessTabHostView, stream: HarnessStreamModel,
    _ reason: String, line: UInt = #line
  ) {
    let draft = stream.composer.draft
    XCTAssertEqual(host.fileDropView.draggingUpdated(drag), [], reason, line: line)
    XCTAssertFalse(showsDropIndicator(host), reason, line: line)
    XCTAssertFalse(host.fileDropView.performDragOperation(drag), reason, line: line)
    XCTAssertEqual(stream.composer.draft, draft, reason, line: line)
  }

  private func fileDrag(
    _ urls: [URL], operations: NSDragOperation = [.copy, .move]
  ) -> FakeDraggingInfo {
    let pasteboard = NSPasteboard.withUniqueName()
    addTeardownBlock { pasteboard.releaseGlobally() }
    pasteboard.writeObjects(urls.map { $0 as NSURL })
    return FakeDraggingInfo(at: .zero, pasteboard: pasteboard, operations: operations)
  }

  private func showsDropIndicator(_ host: HarnessTabHostView) -> Bool {
    host.fileDropView.subviews.contains { !$0.isHidden }
  }
}
