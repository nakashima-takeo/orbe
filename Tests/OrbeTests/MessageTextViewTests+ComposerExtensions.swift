import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `u9` で追加した `MessageTextView` 拡張——複数行モードの `Enter` / `Shift+Enter` / リピート抑止、
/// IME 変換中の `moveUp` / `moveDown` 保護と `cancelOperation` リピート抑止、視覚行端判定
/// (`isCaretAtFirstVisualLine` / `isCaretAtLastVisualLine`)、および `applyProgrammaticText` を守る。
///
/// 壊れると何が起きるか。ハーネス入力欄で日本語変換中に `↑↓` が履歴や補完へ誤発火する。
/// `Shift+Enter` で改行できず誤送信する。折り返し 2 行目で `↑` を押しただけで編集中テキストが履歴で消える。
/// プログラム置換（履歴復元・スキル挿入）で変換中文字が壊れたり Undo 制御が食い違ったりする。
extension MessageTextViewTests {
  /// 複数行モード（`allowsNewlines = true`）では非リピート修飾なし ↵ のみ `onCommit`、
  /// キーリピート ↵ は無動作、⇧↵ は改行を挿入し、`cancelOperation` のリピートも抑止される。
  func testMultilineEnterCommitsOnceShiftEnterInsertsNewlineAndRepeatIsIgnored() throws {
    let (window, field) = makeHostedField(width: 300)
    field.allowsNewlines = true
    field.string = "hello"
    field.setSelectedRange(NSRange(location: 5, length: 0))

    var commits = 0
    var escapes = 0
    field.onCommit = { commits += 1 }
    field.onEscape = { escapes += 1 }

    // ⇧↵ は改行を挿入しコミットしない。
    try sendKey(36, "\r", [.shift], to: window)
    XCTAssertEqual(field.string, "hello\n", "複数行モードの ⇧↵ は改行を入れる")
    XCTAssertEqual(commits, 0)

    // キーリピートの ↵・Esc は無視し、非リピートのみ通知する。
    try sendKey(36, "\r", [], repeat: true, to: window)
    XCTAssertEqual(commits, 0, "キーリピートの ↵ はコミットしない")
    try sendKey(36, "\r", [], to: window)
    XCTAssertEqual(commits, 1, "修飾なし非リピート ↵ でコミットする")
    XCTAssertEqual(field.string, "hello\n", "onCommit 時は改行を追加しない")

    try sendKey(53, "\u{1b}", [], repeat: true, to: window)
    XCTAssertEqual(escapes, 0, "キーリピートの Esc は onEscape を呼ばない")
    try sendKey(53, "\u{1b}", [], to: window)
    XCTAssertEqual(escapes, 1, "非リピート・非変換の Esc は onEscape を呼ぶ")
  }

  /// IME 変換中は `moveUp` / `moveDown` で `onKeyCommand` を呼ばず、非変換時のみ呼ぶ。
  /// 視覚行端判定は空欄・折り返し 2 行・明示 2 行・末尾改行後空行で先頭/末尾行を正確に返す。
  func testMoveCommandProtectsIMECompositionAndDetectsVisualLineEdges() {
    let (_, field) = makeHostedField(width: 140)
    var commands: [MessageTextView.KeyCommand] = []
    var consume = true
    field.onKeyCommand = { cmd in
      commands.append(cmd)
      return consume
    }

    // 非変換時: onKeyCommand が呼ばれ true で移動抑止。
    field.string = "line1\nline2"
    field.setSelectedRange(NSRange(location: 8, length: 0))
    field.moveUp(nil)
    field.moveDown(nil)
    XCTAssertEqual(commands, [.moveUp, .moveDown])
    XCTAssertEqual(field.selectedRange().location, 8, "true 返却時は既定カーソル移動を抑止")

    // IME 変換中: moveUp / moveDown それぞれで onKeyCommand を一切呼ばない（super が変換を解くため各前に再設定）。
    let markComposing = {
      field.setMarkedText(
        "へんかん", selectedRange: NSRange(location: 4, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      XCTAssertTrue(field.hasMarkedText())
    }
    commands.removeAll()
    markComposing()
    field.moveUp(nil)
    markComposing()
    field.moveDown(nil)
    XCTAssertTrue(commands.isEmpty, "IME 変換中の ↑↓ は onKeyCommand を誤発火させない")
    field.unmarkText()

    // false 返却時は既定のカーソル移動が動く。
    consume = false
    field.string = "line1\nline2"
    field.setSelectedRange(NSRange(location: 8, length: 0))
    field.moveUp(nil)
    XCTAssertLessThan(field.selectedRange().location, 6, "false 返却時は 1 行目へ移動する")

    assertVisualLineEdges(in: field)
  }

  /// `applyProgrammaticText` は IME 変換中を確定して全文置換しキャレットを末尾へ置く。
  /// `discardUndo: false` は Undo 可能、`discardUndo: true` は Undo 履歴を破棄する。
  func testApplyProgrammaticTextConfirmsCompositionPlacesCaretAndControlsUndo() {
    let (_, field) = makeHostedField(width: 300)
    let undoDelegate = DedicatedUndoDelegate()
    field.delegate = undoDelegate
    field.string = "base"

    // 変換中テキストがある別イベント後に discardUndo: false の置換 → 変換確定＋末尾キャレット＋Undo 可。
    field.setSelectedRange(NSRange(location: 4, length: 0))
    field.setMarkedText(
      "かな", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(field.hasMarkedText())
    nextTurn()

    field.applyProgrammaticText("/plan baseかな", discardUndo: false)
    XCTAssertFalse(field.hasMarkedText(), "置換前に IME 変換を確定解除する")
    XCTAssertEqual(field.string, "/plan baseかな")
    XCTAssertEqual(field.selectedRange(), NSRange(location: 12, length: 0), "キャレットが末尾へ置かれる")
    XCTAssertTrue(undoDelegate.undo.canUndo, "discardUndo: false は Undo 履歴を積む")

    undoDelegate.undo.undo()
    XCTAssertEqual(field.string, "baseかな", "Undo で置換前の確定文字列へ戻せる")

    // discardUndo: true は Undo 履歴を破棄して置換する。
    field.applyProgrammaticText("from-history", discardUndo: true)
    XCTAssertEqual(field.string, "from-history")
    XCTAssertEqual(field.selectedRange(), NSRange(location: 12, length: 0))
    XCTAssertFalse(undoDelegate.undo.canUndo, "discardUndo: true は Undo 履歴を破棄する")
  }

  // MARK: - Helpers

  private func makeHostedField(width: CGFloat) -> (NSWindow, MessageTextView) {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width + 40, height: 120),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let field = MessageTextView(
      metrics: .init(
        font: .systemFont(ofSize: 13), height: 22, lineHeight: 22, leading: 0, trailing: 0))
    field.frame = NSRect(x: 0, y: 0, width: width, height: 66)
    window.contentView?.addSubview(field)
    holdUntilTestEnds(window)
    window.makeFirstResponder(field)
    return (window, field)
  }

  private func sendKey(
    _ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = [],
    repeat isRepeat: Bool = false, to window: NSWindow
  ) throws {
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: chars, charactersIgnoringModifiers: chars,
        isARepeat: isRepeat, keyCode: code))
    deliverKeyDown(event, to: window)
  }

  private func assertVisualLineEdges(in field: MessageTextView) {
    field.string = ""
    XCTAssertTrue(field.isCaretAtFirstVisualLine)
    XCTAssertTrue(field.isCaretAtLastVisualLine)

    // 改行なしの長文を幅 140pt で自動折り返しさせ、1 行目と 2 行目を判定する。
    let longText = String(repeating: "word ", count: 12)
    field.string = longText
    field.setSelectedRange(NSRange(location: 0, length: 0))
    XCTAssertTrue(field.isCaretAtFirstVisualLine, "折り返し先頭視覚行は first == true")
    XCTAssertFalse(field.isCaretAtLastVisualLine, "折り返し先頭視覚行は last == false")
    field.setSelectedRange(NSRange(location: (longText as NSString).length, length: 0))
    XCTAssertFalse(field.isCaretAtFirstVisualLine, "折り返し末尾視覚行は first == false")
    XCTAssertTrue(field.isCaretAtLastVisualLine, "折り返し末尾視覚行は last == true")

    // 末尾改行の直後（extraLineFragmentRect の空行）は先頭行ではなく末尾行。
    field.string = "abc\n"
    field.setSelectedRange(NSRange(location: 0, length: 0))
    XCTAssertTrue(field.isCaretAtFirstVisualLine)
    XCTAssertFalse(field.isCaretAtLastVisualLine, "末尾改行ありの 1 行目は last == false")
    field.setSelectedRange(NSRange(location: 4, length: 0))
    XCTAssertFalse(field.isCaretAtFirstVisualLine, "末尾改行後の空行は first == false")
    XCTAssertTrue(field.isCaretAtLastVisualLine, "末尾改行後の空行は last == true")
  }
}

private final class DedicatedUndoDelegate: NSObject, NSTextViewDelegate {
  let undo = UndoManager()

  func undoManager(for view: NSTextView) -> UndoManager? { undo }
}
