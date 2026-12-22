import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 欄への貼り付け。
///
/// 壊れると何が起きるか。1 行の欄へ改行が入る。貼り付けた文だけ字体が変わる。直前の打鍵ごと取り消される。
extension MessageTextViewTests {
  func testPasteInsertsPlainTextWithFieldAttributesAndUndoesAlone() throws {
    let field = pasteField()
    let undoOwner = PasteUndoDelegate()
    field.delegate = undoOwner
    field.insertText("ab", replacementRange: NSRange(location: NSNotFound, length: 0))
    nextTurn()
    field.setSelectedRange(NSRange(location: 1, length: 0))

    AppPasteboard.copy("1\r\n2")
    field.paste(nil)
    XCTAssertEqual(field.string, "a1\r\n2b")
    XCTAssertEqual(field.selectedRange(), NSRange(location: 5, length: 0))
    let font = field.textStorage?.attribute(.font, at: 2, effectiveRange: nil) as? NSFont
    XCTAssertEqual(font?.pointSize, 12.5)
    nextTurn()
    undoOwner.undo.undo()
    XCTAssertEqual(field.string, "ab", "貼り付けだけを取り消す")
  }

  func testPasteInSingleLineModeReplacesNewlinesWithSpaces() {
    let field = pasteField()
    field.allowsNewlines = false
    AppPasteboard.copy("a\r\nb\nc\rd")
    field.pasteAsPlainText(nil)
    XCTAssertEqual(field.string, "a b c d")
  }

  func testPasteIsUnavailableWithoutTextOrWhenReadOnly() {
    let field = pasteField()
    let item = NSMenuItem(title: "", action: #selector(NSText.paste(_:)), keyEquivalent: "")
    AppPasteboard.current.clearContents()
    XCTAssertFalse(field.validateUserInterfaceItem(item))
    field.paste(nil)
    XCTAssertEqual(field.string, "")

    AppPasteboard.copy("text")
    XCTAssertTrue(field.validateUserInterfaceItem(item))
    field.isEditable = false
    XCTAssertFalse(field.validateUserInterfaceItem(item))
    field.paste(nil)
    XCTAssertEqual(field.string, "")
  }

  private func pasteField() -> MessageTextView {
    MessageTextView(
      metrics: .init(
        font: .systemFont(ofSize: 12.5), height: 30, lineHeight: 20, leading: 0, trailing: 0))
  }
}

private final class PasteUndoDelegate: NSObject, NSTextViewDelegate {
  let undo = UndoManager()

  func undoManager(for view: NSTextView) -> UndoManager? { undo }
}
