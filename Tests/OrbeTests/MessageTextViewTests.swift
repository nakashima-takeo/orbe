import AppKit
import XCTest

@testable import Orbe

@MainActor
final class MessageTextViewTests: OrbeTestCase {
  private func field() -> MessageTextView {
    MessageTextView(
      metrics: .init(
        font: .systemFont(ofSize: 12.5), height: 30, lineHeight: 20, leading: 0, trailing: 0))
  }

  private func height(_ field: MessageTextView) -> CGFloat {
    field.fittingHeight(width: 300, maxLines: 10)
  }

  func testAFieldWithALineHeightGrowsByThatHeightPerLineUpToTenLines() {
    let field = field()
    XCTAssertEqual(height(field), 30, accuracy: 0.5, "空")

    field.string = ["a", "b", "c"].joined(separator: "\n")
    XCTAssertEqual(height(field), 70, accuracy: 0.5, "3 行")
    field.string = Array(repeating: "ปั้ญู", count: 3).joined(separator: "\n")
    XCTAssertEqual(height(field), 70, accuracy: 0.5, "字の高い 3 行")
    field.frame.size.width = 300
    field.sizeToFit()
    XCTAssertEqual(field.frame.height, 70, accuracy: 0.5, "字の高い 3 行を表示したときの高さも、測った高さと同じ")
    field.string = Array(repeating: "a", count: 12).joined(separator: "\n")
    XCTAssertEqual(height(field), 210, accuracy: 0.5, "10 行で止まる")

    field.string = ""
    field.insertText("a\nb\nc", replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertEqual(height(field), 70, accuracy: 0.5, "打った 3 行")
  }

  func testTheEmptyLineAfterATrailingNewlineHasTheLineHeight() {
    let set = field()
    set.string = "a\n"
    XCTAssertEqual(height(set), 50, accuracy: 0.5, "入れ直した、末尾の改行の後の行")

    let typed = field()
    typed.insertText("a\n", replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertEqual(height(typed), 50, accuracy: 0.5, "打った、末尾の改行の後の行")

    let replaced = field()
    replaced.string = "ปั้ญู"
    replaced.string = "a\n"
    XCTAssertEqual(height(replaced), 50, accuracy: 0.5, "字の高い文字列を入れた後に入れ直した、末尾の改行の後の行")
    replaced.frame.size.width = 300
    replaced.sizeToFit()
    XCTAssertEqual(replaced.frame.height, 50, accuracy: 0.5, "表示したときの高さも、測った高さと同じ")
  }

  func testEscapeIsReportedOnlyWhileNotComposing() {
    let field = field()
    var escapes = 0
    field.onEscape = { escapes += 1 }
    let escape = #selector(NSResponder.cancelOperation(_:))

    field.doCommand(by: escape)
    XCTAssertEqual(escapes, 1, "変換中でなければ呼ぶ")

    field.setMarkedText(
      "かん", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(field.hasMarkedText(), "前提: 変換中")
    field.doCommand(by: escape)
    XCTAssertEqual(escapes, 1, "変換中は呼ばない")
  }

  private final class EscapeCountingWindow: NSWindow {
    var escapes = 0

    override func cancelOperation(_ sender: Any?) { escapes += 1 }
  }

  func testEscapeInAFieldWithoutTheReportGoesOnToTheWindow() throws {
    let window = EscapeCountingWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: [.borderless],
      backing: .buffered, defer: false)
    let field = field()
    field.frame = NSRect(x: 0, y: 0, width: 300, height: 30)
    window.contentView?.addSubview(field)
    holdUntilTestEnds(window)
    window.makeFirstResponder(field)
    field.insertText("fix", replacementRange: NSRange(location: NSNotFound, length: 0))

    let escape = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
        isARepeat: false, keyCode: 53))
    deliverKeyDown(escape, to: window)
    XCTAssertEqual(window.escapes, 1, "esc の命令は窓まで渡る")
    XCTAssertTrue(window.firstResponder === field, "フォーカスは欄に残る")
    XCTAssertEqual(field.string, "fix", "打った文は残る")
  }

  func testSingleLineModeBlocksNewlinesAndRoutesCommit() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: [.borderless],
      backing: .buffered, defer: false)
    let field = field()
    field.allowsNewlines = false
    field.frame = NSRect(x: 0, y: 0, width: 300, height: 30)
    window.contentView?.addSubview(field)
    holdUntilTestEnds(window)
    window.makeFirstResponder(field)
    field.string = "claude"

    var commits = 0
    field.onCommit = { commits += 1 }

    func key(
      _ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = [], repeat r: Bool = false
    )
      throws
    {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: chars, charactersIgnoringModifiers: chars,
          isARepeat: r, keyCode: code))
      deliverKeyDown(event, to: window)
    }

    try key(36, "\r", [.shift])
    field.insertLineBreak(nil)
    field.insertNewline(nil)
    field.insertNewlineIgnoringFieldEditor(nil)
    field.insertParagraphSeparator(nil)
    XCTAssertEqual(field.string, "claude", "⇧↵・⌃↵・⌥↵・段落区切り・合成改行は改行を入れない")
    XCTAssertEqual(commits, 0)

    try key(36, "\r", repeat: true)
    XCTAssertEqual(commits, 0, "キーリピートの ↵ は確定しない")
    try key(36, "\r")
    XCTAssertEqual(commits, 1, "修飾なし ↵ で確定する")
  }
}
