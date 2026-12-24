import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 表示中のメッセージ欄の寸法の変更。
///
/// 壊れると何が起きるか。文字サイズを変えると書きかけ・選択・取り消しの履歴が消える。取り消しで戻った文字だけ前の大きさになる。
/// IME の変換が途切れる。空の欄が前の高さのまま残る。
extension MessageTextViewTests {
  private static let small = MessageTextView.Metrics(
    font: .systemFont(ofSize: 13), height: 22, lineHeight: 22, leading: 0, trailing: 0)
  private static let large = MessageTextView.Metrics(
    font: .systemFont(ofSize: 26), height: 44, lineHeight: 44, leading: 0, trailing: 0)

  func testApplyMetricsKeepsTextSelectionAndUndoHistory() throws {
    let (field, delegate) = makeEditingField()
    let undo = delegate.undo
    field.insertText("abc\ndef", replacementRange: Self.noRange)
    field.breakUndoCoalescing()
    undo.endUndoGrouping()
    undo.beginUndoGrouping()
    field.insertText("", replacementRange: NSRange(location: 1, length: 2))
    undo.endUndoGrouping()
    field.setSelectedRange(NSRange(location: 0, length: 3))
    var changes = 0
    let observer = NotificationCenter.default.addObserver(
      forName: NSText.didChangeNotification, object: field, queue: nil
    ) { _ in changes += 1 }
    defer { NotificationCenter.default.removeObserver(observer) }

    field.applyMetrics(Self.large)

    XCTAssertEqual(field.string, "a\ndef")
    XCTAssertEqual(field.selectedRange(), NSRange(location: 0, length: 3))
    XCTAssertEqual(changes, 0, "編集として知らせない")
    assertUniformFont(field, Self.large.font)
    XCTAssertEqual(field.fittingHeight(width: 300, maxLines: 10), 88, accuracy: 0.5)

    undo.undo()
    XCTAssertEqual(field.string, "abc\ndef")
    assertUniformFont(field, Self.large.font)
    XCTAssertEqual(field.fittingHeight(width: 300, maxLines: 10), 88, accuracy: 0.5)
    undo.beginUndoGrouping()
    field.insertText("追記", replacementRange: NSRange(location: 1, length: 0))
    undo.endUndoGrouping()
    assertUniformFont(field, Self.large.font)
    XCTAssertTrue(undo.canUndo)
  }

  func testApplyMetricsResizesAnEmptyFieldInBothDirections() {
    for typesFirst in [false, true] {
      let (field, delegate) = makeEditingField()
      defer { withExtendedLifetime(delegate) {} }
      if typesFirst {
        field.insertText("a\n", replacementRange: Self.noRange)
        field.insertText("", replacementRange: NSRange(location: 0, length: 2))
      }
      for metrics in [Self.large, Self.small] {
        field.applyMetrics(metrics)
        let expected = metrics.height
        XCTAssertEqual(field.fittingHeight(width: 300, maxLines: 10), expected, accuracy: 0.5)
        field.sizeToFit()
        let caretLine = field.layoutManager?.extraLineFragmentRect.height ?? 0
        XCTAssertEqual(caretLine, expected, accuracy: 0.5, "挿入点の行の高さ")
      }
    }
  }

  func testApplyMetricsKeepsComposition() {
    let (field, delegate) = makeEditingField()
    defer { withExtendedLifetime(delegate) {} }
    field.insertText("前", replacementRange: Self.noRange)
    field.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0), replacementRange: Self.noRange)
    let marked = field.markedRange()

    field.applyMetrics(Self.large)

    XCTAssertTrue(field.hasMarkedText())
    XCTAssertEqual(field.markedRange(), marked)
    assertUniformFont(field, Self.large.font)
    field.insertText("変換", replacementRange: Self.noRange)
    XCTAssertEqual(field.string, "前変換")
    assertUniformFont(field, Self.large.font)
  }

  // MARK: - Helpers

  private static let noRange = NSRange(location: NSNotFound, length: 0)

  private func makeEditingField() -> (MessageTextView, MetricsUndoDelegate) {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 340, height: 200), styleMask: [.borderless],
      backing: .buffered, defer: false)
    let field = MessageTextView(metrics: Self.small)
    field.frame = NSRect(x: 0, y: 0, width: 300, height: 100)
    let delegate = MetricsUndoDelegate()
    field.delegate = delegate
    window.contentView?.addSubview(field)
    holdUntilTestEnds(window)
    window.makeFirstResponder(field)
    delegate.undo.groupsByEvent = false
    delegate.undo.beginUndoGrouping()
    return (field, delegate)
  }

  private func assertUniformFont(
    _ field: MessageTextView, _ font: NSFont, file: StaticString = #filePath, line: UInt = #line
  ) {
    let storage = field.textStorage
    storage?.enumerateAttribute(
      .font, in: NSRange(location: 0, length: storage?.length ?? 0)
    ) { value, range, _ in
      XCTAssertEqual(
        (value as? NSFont)?.pointSize, font.pointSize, "\(range)", file: file, line: line)
    }
  }
}

private final class MetricsUndoDelegate: NSObject, NSTextViewDelegate {
  let undo = UndoManager()

  func undoManager(for view: NSTextView) -> UndoManager? { undo }
}
