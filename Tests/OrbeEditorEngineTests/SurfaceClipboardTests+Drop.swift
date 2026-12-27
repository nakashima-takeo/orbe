import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

extension SurfaceClipboardTests {
  func testDroppingTextFromAnotherAppInsertsItWithTheDocumentLineBreak() throws {
    let opened = try open("ab\r\ncd\r\n")
    _ = host(opened)
    let view = opened.surface.placed.view
    let drag = FakeDraggingInfo(
      at: view.convert(point(opened, row: 1, column: 1), to: nil),
      pasteboard: try dragBoard(string: "x\ny"), operations: .copy)
    XCTAssertEqual(view.draggingEntered(drag), .copy)
    XCTAssertEqual(opened.surface.drawn.drop, 5, "落とす位置の印")
    view.draggingExited(drag)
    XCTAssertNil(opened.surface.drawn.drop, "外れたら消す")
    _ = view.draggingUpdated(drag)
    XCTAssertTrue(view.performDragOperation(drag))
    view.concludeDragOperation(drag)
    XCTAssertEqual(text(opened.document), "ab\r\ncx\r\nyd\r\n")
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 5, length: 4), "落とした文字列を選ぶ")
    XCTAssertNil(opened.surface.drawn.drop)
  }

  func testDroppingOwnTextMovesItOrCopiesWithOption() throws {
    let opened = try open("abc def\n")
    _ = host(opened)
    let view = opened.surface.placed.view
    let board = try dragBoard(string: "abc")
    let end = view.convert(point(opened, row: 0, column: 7), to: nil)
    view.draggedText = (opened.surface, NSRange(location: 0, length: 3))
    let move = FakeDraggingInfo(at: end, pasteboard: board, source: view)
    XCTAssertEqual(view.draggingUpdated(move), .move)
    XCTAssertTrue(view.performDragOperation(move))
    XCTAssertEqual(text(opened.document), " defabc\n")
    try XCTUnwrap(view.undoManager).undo()
    XCTAssertEqual(text(opened.document), "abc def\n", "移動は 1 回の undo で戻る")

    view.draggedText = (opened.surface, NSRange(location: 0, length: 3))
    let copy = FakeDraggingInfo(at: end, pasteboard: board, source: view, operations: .copy)
    XCTAssertEqual(view.draggingUpdated(copy), .copy)
    XCTAssertTrue(view.performDragOperation(copy))
    XCTAssertEqual(text(opened.document), "abc defabc\n", "元の字を残す")
  }

  func testDroppingAfterReplacingFromDiskCopiesInsteadOfMoving() throws {
    let opened = try open("abc def\n")
    _ = host(opened)
    let view = opened.surface.placed.view
    view.draggedText = (opened.surface, NSRange(location: 0, length: 3))
    opened.surface.replaceAll(with: "xyz uvw\n")
    let drop = FakeDraggingInfo(
      at: view.convert(point(opened, row: 0, column: 7), to: nil),
      pasteboard: try dragBoard(string: "abc"), source: view)
    XCTAssertTrue(view.performDragOperation(drop))
    XCTAssertEqual(text(opened.document), "xyz uvwabc\n")
  }

  func testDroppingFinderFilesAsksTheHostToOpenThem() throws {
    let opened = try open("abc\n")
    _ = host(opened)
    let hostSide = RecordingHost()
    opened.surface.host = hostSide
    let view = opened.surface.placed.view
    let file = URL(fileURLWithPath: "/tmp/a.txt")
    let board = try dragBoard(string: nil)
    board.writeObjects([file as NSURL])
    let drop = FakeDraggingInfo(
      at: view.convert(point(opened, row: 0, column: 1), to: nil), pasteboard: board,
      operations: .copy)
    XCTAssertEqual(view.currentModifierFlags(), [])
    XCTAssertEqual(view.draggingEntered(drop), .copy)
    XCTAssertNil(opened.surface.drawn.drop)
    XCTAssertEqual(view.draggingUpdated(drop), .copy)
    XCTAssertNil(opened.surface.drawn.drop)
    XCTAssertTrue(view.performDragOperation(drop))
    XCTAssertEqual(hostSide.openedFiles, [[file]])
    XCTAssertEqual(text(opened.document), "abc\n")
  }

  func testFinderFileDropsFollowShiftDuringTheDragAndAtDrop() throws {
    let files = [URL(fileURLWithPath: "/tmp/a.txt"), URL(fileURLWithPath: "/tmp/b c.md")]
    let board = try dragBoard(string: nil)
    board.writeObjects(files as [NSURL])
    let released: NSEvent.ModifierFlags = []
    let pressed: NSEvent.ModifierFlags = [.shift]
    for (entered, updated, dropped) in [
      (pressed, pressed, pressed),
      (released, pressed, pressed),
      (pressed, released, released),
      (pressed, pressed, released),
    ] {
      let sequence = "\(entered) → \(updated) → \(dropped)"
      let opened = try open("abc\n")
      _ = host(opened)
      let hostSide = RecordingHost()
      hostSide.formatFilePaths = { urls in urls.map { "\"\($0.path)\"" }.joined(separator: " ") }
      opened.surface.host = hostSide
      let view = opened.surface.placed.view
      var liveFlags = entered
      view.currentModifierFlags = { liveFlags }
      let drop = FakeDraggingInfo(
        at: view.convert(point(opened, row: 0, column: 1), to: nil), pasteboard: board,
        operations: .copy)

      XCTAssertEqual(view.draggingEntered(drop), .copy, sequence)
      XCTAssertEqual(opened.surface.drawn.drop, entered == pressed ? 1 : nil, sequence)
      liveFlags = updated
      XCTAssertEqual(view.draggingUpdated(drop), .copy, sequence)
      XCTAssertEqual(opened.surface.drawn.drop, updated == pressed ? 1 : nil, sequence)
      liveFlags = dropped
      XCTAssertTrue(view.performDragOperation(drop), sequence)
      XCTAssertNil(opened.surface.drawn.drop, sequence)
      XCTAssertEqual(hostSide.openedFiles, dropped == pressed ? [] : [files], sequence)
      let expected = dropped == pressed ? "a\"/tmp/a.txt\" \"/tmp/b c.md\"bc\n" : "abc\n"
      XCTAssertEqual(text(opened.document), expected, sequence)
    }
  }

  func testDropAutoscrollFromTheAppKitEntryAdvancesWithTheCurrentTime() throws {
    let opened = try open(rows(400))
    _ = host(opened)
    let view = opened.surface.placed.view
    let inBand = CGPoint(
      x: opened.surface.surfaceLayout.text.midX,
      y: view.bounds.height - opened.surface.config.lineHeight / 2)
    let drag = FakeDraggingInfo(
      at: view.convert(inBand, to: nil), pasteboard: try dragBoard(string: "x"))
    _ = view.draggingEntered(drag)
    XCTAssertTrue(
      waitUntil {
        _ = view.draggingUpdated(drag)
        return opened.surface.scrollPosition.y > 0
      }, "帯の中に留めている間、呼ばれるたびにスクロールを進める")
    view.draggingExited(drag)
  }

  func testDropRules() {
    let files = [URL(fileURLWithPath: "/tmp/a.txt")]
    let dragged = NSRange(location: 4, length: 3)
    func plan(
      _ offset: Int?, files: [URL]? = nil, string: String? = "s", dragged: NSRange? = nil,
      copying: Bool = false, shift: Bool = false, opensFiles: Bool = true, inserts: Bool = true
    ) -> DropPlan {
      DropRules.plan(
        DropSituation(
          offset: offset, files: files, string: string, dragged: dragged, copying: copying,
          shift: shift, opensFiles: opensFiles, inserts: inserts))
    }
    XCTAssertEqual(plan(nil), DropPlan(), "本文の外")
    XCTAssertEqual(plan(2, files: files), DropPlan(operation: .copy, action: .open(files)))
    XCTAssertEqual(
      plan(2, files: files, shift: true),
      DropPlan(operation: .copy, indicator: 2, action: .insertPaths(files, at: 2)))
    XCTAssertEqual(plan(2, files: files, opensFiles: false), DropPlan(), "載せる側がいなければ受けない")
    XCTAssertEqual(plan(2, files: files, shift: true, inserts: false), DropPlan(), "読むだけならパスも入れない")
    XCTAssertEqual(plan(2, string: nil), DropPlan(), "平文もファイルも無い")
    XCTAssertEqual(
      plan(2), DropPlan(operation: .copy, indicator: 2, action: .insert("s", at: 2, moving: nil)),
      "他の送り手はコピー")
    XCTAssertEqual(
      plan(0, dragged: dragged),
      DropPlan(operation: .move, indicator: 0, action: .insert("s", at: 0, moving: dragged)))
    for inside in [4, 5, 7] {
      XCTAssertEqual(plan(inside, dragged: dragged), DropPlan(), "選択の中へは移さない（\(inside)）")
    }
    XCTAssertEqual(plan(5, dragged: dragged, copying: true), DropPlan(), "コピーでも内側へは写さない")
    for edge in [4, 7] {
      XCTAssertEqual(
        plan(edge, dragged: dragged, copying: true),
        DropPlan(operation: .copy, indicator: edge, action: .insert("s", at: edge, moving: nil)),
        "コピーで端なら隣へ写す（\(edge)）")
    }
  }

  private func dragBoard(string: String?) throws -> NSPasteboard {
    let board = NSPasteboard(name: NSPasteboard.Name("dev.orbe.test.\(UUID().uuidString)"))
    addTeardownBlock { board.releaseGlobally() }
    board.clearContents()
    if let string { board.setString(string, forType: .string) }
    return board
  }
}
