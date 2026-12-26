import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceReadOnlyTests: EngineTestCase {
  private let source = "let a = 1\nlet b = 2\n"

  private func openReadOnly() throws -> Opened {
    let opened = try open(source)
    _ = host(opened)
    opened.surface.isEditable = false
    return opened
  }

  func testEditingEntrancesLeaveTheTextAlone() throws {
    let opened = try openReadOnly()
    let view = opened.surface.placed.view
    let board = privatePasteboard(opened)
    opened.surface.selectedRange = NSRange(location: 4, length: 1)
    type(opened, "xyz")
    try key(opened, "\r")
    view.deleteBackward(nil)
    view.insertNewline(nil)
    view.uppercaseWord(nil)
    view.yank(nil)
    view.cut(nil)
    board.clearContents()
    board.setString("pasted", forType: .string)
    view.paste(nil)
    XCTAssertFalse(view.readSelection(from: board))
    IMECall.mark("あ").send(to: view)
    IMECall.insert("い").send(to: view)
    XCTAssertEqual(text(opened.document), source)
    XCTAssertFalse(view.hasMarkedText())
    XCTAssertFalse(opened.surface.editor.undoManager.canUndo, "undo を積まない")
    view.copy(nil)
    XCTAssertEqual(board.string(forType: .string), "a", "選択は残り、写せる")
    view.moveDown(nil)
    XCTAssertEqual(opened.surface.caretLocation, 15, "移動は効く")
    view.selectAll(nil)
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 0, length: 20))
  }

  func testReadOnlyBodyHasNoInputContext() throws {
    let opened = try openReadOnly()
    XCTAssertNil(opened.surface.placed.view.inputContext)
    opened.surface.isEditable = true
    XCTAssertNotNil(opened.surface.placed.view.inputContext)
  }

  func testEditMenuItemsAreDisabled() throws {
    let opened = try open(source)
    _ = host(opened)
    let board = privatePasteboard(opened)
    board.setString("y", forType: .string)
    type(opened, "z")
    let view = opened.surface.placed.view
    func enabled(_ action: Selector) -> Bool {
      view.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
    }
    XCTAssertTrue(enabled(#selector(MetalTextView.undo(_:))), "前提: 編集できる面で取り消せる")
    opened.surface.isEditable = false
    for action in [
      #selector(MetalTextView.undo(_:)), #selector(MetalTextView.redo(_:)),
      #selector(MetalTextView.cut(_:)), #selector(MetalTextView.paste(_:)),
      #selector(MetalTextView.pasteAsPlainText(_:)), #selector(MetalTextView.delete(_:)),
      #selector(MetalTextView.uppercaseWord(_:)),
    ] {
      XCTAssertFalse(enabled(action), "\(action) は無効")
    }
    XCTAssertTrue(enabled(#selector(MetalTextView.copy(_:))))
    XCTAssertTrue(enabled(#selector(MetalTextView.selectAll(_:))))
    view.undo(nil)
    XCTAssertEqual(text(opened.document), "z" + source, "取り消すは効かない")
    XCTAssertNil(
      view.validRequestor(forSendType: nil, returnType: .string), "サービスから字を受けない")
  }

  func testReplacingTheWholeTextDoesNotPileUndo() throws {
    let opened = try openReadOnly()
    opened.surface.replaceAll(with: "let c = 3\n")
    opened.surface.replaceAll(with: "let d = 4\n")
    XCTAssertEqual(text(opened.document), "let d = 4\n")
    XCTAssertFalse(opened.surface.editor.undoManager.canUndo)
  }

  func testReplacingTheWholeTextDropsEarlierUndo() throws {
    let opened = try open(source)
    _ = host(opened)
    type(opened, "z")
    XCTAssertTrue(opened.surface.editor.undoManager.canUndo, "前提: 取り消せる")
    opened.surface.isEditable = false
    opened.surface.replaceAll(with: "zQQ\n")
    opened.surface.isEditable = true
    XCTAssertFalse(opened.surface.editor.undoManager.canUndo)
    opened.surface.placed.view.undo(nil)
    XCTAssertEqual(text(opened.document), "zQQ\n")
  }

  func testDropsInsertNothingButFilesStillOpen() throws {
    let opened = try openReadOnly()
    let hostSide = RecordingHost()
    opened.surface.host = hostSide
    let view = opened.surface.placed.view
    let at = view.convert(point(opened, row: 0, column: 3), to: nil)
    let board = privatePasteboard(opened)
    board.clearContents()
    board.setString("x", forType: .string)
    XCTAssertFalse(view.performDragOperation(FakeDraggingInfo(at: at, pasteboard: board)))
    let file = URL(fileURLWithPath: "/tmp/a.swift")
    board.clearContents()
    board.writeObjects([file as NSURL])
    let drop = FakeDraggingInfo(at: at, pasteboard: board)
    XCTAssertTrue(view.performDragOperation(drop))
    XCTAssertEqual(hostSide.openedFiles, [[file]])

    view.currentModifierFlags = { [.shift] }
    XCTAssertEqual(view.draggingEntered(drop), [])
    XCTAssertNil(opened.surface.drawn.drop)
    XCTAssertFalse(view.performDragOperation(drop))
    XCTAssertEqual(hostSide.openedFiles, [[file]])
    XCTAssertEqual(text(opened.document), source)
  }
}
