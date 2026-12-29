import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class EditCommandsTests: XCTestCase {

  func testWordRulesMatchVSCode() {
    XCTAssertGreaterThan(VSCodeEditCases.cases.count, 100)
    for c in VSCodeEditCases.cases {
      let text = TextRope(c.text)
      let label = "\(c.text.debugDescription) @\(c.offset)"
      XCTAssertEqual(
        EditCommands.wordLeft(from: c.offset, text, alone: true), c.wordLeft, "⌥← \(label)")
      XCTAssertEqual(EditCommands.wordRight(from: c.offset, text), c.wordRight, "⌥→ \(label)")
      let cursor = Cursor(c.offset)
      let left = EditCommands.deleteWordLeftRange(cursor, text)
      XCTAssertEqual(Self.bounds(left), Self.nonEmpty(c.deleteLeft), "⌥⌫ \(label)")
      let right = EditCommands.deleteWordRightRange(cursor, text)
      XCTAssertEqual(Self.bounds(right), Self.nonEmpty(c.deleteRight), "⌥⌦ \(label)")
      let word = EditCommands.wordRange(at: c.offset, text)
      XCTAssertEqual([word.location, NSMaxRange(word)], c.word, "語 \(label)")
      let home = EditCommands.move(
        Cursor(c.offset), .home, extending: false, alone: true, Editing.environment(text))
      XCTAssertEqual(home.position, c.home, "⌘← \(label)")
    }
  }

  private static func bounds(_ range: NSRange?) -> [Int] {
    range.map { [$0.location, NSMaxRange($0)] } ?? []
  }

  private static func nonEmpty(_ bounds: [Int]) -> [Int] {
    bounds.count == 2 && bounds[0] == bounds[1] ? [] : bounds
  }

  func testArrowsAndForwardDeleteKeepCRLFWhole() {
    XCTAssertEqual(Editing.run(.move(.right, extending: false), on: "ab|\r\ncd"), "ab\r\n|cd")
    XCTAssertEqual(Editing.run(.move(.left, extending: false), on: "ab\r\n|cd"), "ab|\r\ncd")
    XCTAssertEqual(Editing.run(.deleteForward, on: "ab|\r\ncd"), "ab|cd")
  }

  func testGraphemeBoundariesMatchNSTextView() {
    let words = [
      "กำลัง", "น้ำ", "ที่นี่", "क्षत्रिय", "हिन्दी", "किताब", "துறை", "বাংলা", "ગુજરાતી", "తెలుగు",
      "ਪੰਜਾਬੀ", "සිංහල", "👨‍👩‍👧‍👦x", "🇯🇵🇺🇸", "👍🏽a", "1\u{FE0F}\u{20E3}", "e\u{301}\u{323}", "か\u{3099}き",
      "ﾊﾞｶ", "한국어", "\u{1100}\u{1161}\u{11A8}",
    ]
    for word in words {
      var boundaries = [0]
      for character in word { boundaries.append(boundaries.last! + character.utf16.count) }
      let text = TextRope(word)
      let view = NSTextView(usingTextLayoutManager: true)
      view.string = word
      let label = word.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
      for (from, to) in zip(boundaries, boundaries.dropFirst()) {
        view.setSelectedRange(NSRange(location: from, length: 0))
        view.moveRight(nil)
        XCTAssertEqual(view.selectedRange().location, to, "NSTextView → [\(label)] @\(from)")
        view.setSelectedRange(NSRange(location: to, length: 0))
        view.moveLeft(nil)
        XCTAssertEqual(view.selectedRange().location, from, "NSTextView ← [\(label)] @\(to)")
        XCTAssertEqual(
          position(after: .move(.right, extending: false), at: from, text), to,
          "→ [\(label)] @\(from)")
        XCTAssertEqual(
          position(after: .move(.left, extending: false), at: to, text), from, "← [\(label)] @\(to)"
        )
        let deleted = EditCommands.run(
          .deleteForward, EditState(cursors: CursorList(Cursor(from))), Editing.environment(text))
        XCTAssertEqual(
          deleted.edits.edits.map(\.range), [NSRange(location: from, length: to - from)],
          "⌦ [\(label)] @\(from)")
      }
    }
  }

  private func position(after command: EditCommand, at offset: Int, _ text: TextRope) -> Int {
    EditCommands.run(
      command, EditState(cursors: CursorList(Cursor(offset))), Editing.environment(text)
    )
    .state.cursors.primary.position
  }

  func testLongRunsOfFlagsPairFromTheirHead() {
    let flags = "x" + String(repeating: "🇯🇵", count: 60)
    let text = TextRope(flags)
    var position = text.length
    while position > 1 {
      let previous = text.previousBoundary(before: position)
      XCTAssertEqual(position - previous, 4, "@\(position)")
      position = previous
    }
    XCTAssertEqual(text.nextBoundary(after: 1 + 4 * 30), 1 + 4 * 31)
  }

  func testBackspaceDeletesLikeNSTextView() {
    let samples = [
      "a👨‍👩‍👧‍👦", "🇯🇵🇺🇸", "a👍🏽", "1\u{FE0F}\u{20E3}", "e\u{301}", "x\u{301}\u{302}", "か\u{3099}",
      "ﾊﾞ", "\u{1100}\u{1161}\u{11A8}", "가\u{301}", "☺\u{FE0E}", "कि", "क्ष", "กี", "بَ", "שָׁ",
      "ab\r\n", "abc", "",
    ]
    for sample in samples {
      for following in ["", "z"] {
        let view = NSTextView(usingTextLayoutManager: true)
        view.string = sample + following
        view.setSelectedRange(NSRange(location: (sample as NSString).length, length: 0))
        view.deleteBackward(nil)
        let caret = view.selectedRange().location
        let expected = (view.string as NSString).replacingCharacters(
          in: NSRange(location: caret, length: 0), with: "|")
        XCTAssertEqual(
          Editing.run(.deleteBackward, on: sample + "|" + following), expected,
          "\(sample.unicodeScalars.map { String($0.value, radix: 16) }) + \(following)")
      }
    }
    XCTAssertEqual(Editing.run(.deleteBackward, on: "|ab"), "|ab", "先頭は何もしない")
    XCTAssertEqual(Editing.run(.deleteBackwardDecomposing, on: "é|"), "e|", "⌃⌫ は前の字を分解して最後だけ")
  }

  func testDeletionsAcrossALineBreakKeepCRLFWhole() {
    let backward: [(String, EditCommand)] = [
      ("⌫", .deleteBackward), ("⌃⌫", .deleteBackwardDecomposing), ("⌥⌫", .deleteWordBackward),
      ("⌘⌫", .deleteToLineStart), ("行頭までのキル", .kill(forward: false)),
    ]
    for (name, command) in backward {
      XCTAssertEqual(Editing.run(command, on: "ab\r\n|cd\r\nef"), "ab|cd\r\nef", name)
    }
    let forward: [(String, EditCommand)] = [
      ("⌦", .deleteForward), ("⌥⌦", .deleteWordForward), ("行末まで", .deleteToLineEnd),
      ("⌃K", .kill(forward: true)),
    ]
    for (name, command) in forward {
      XCTAssertEqual(Editing.run(command, on: "ab|\r\ncd\r\nef"), "ab|cd\r\nef", name)
    }
  }

  func testBackspaceInIndentationDeletesToThePreviousTabStop() {
    XCTAssertEqual(Editing.run(.deleteBackward, on: "      |x"), "    |x")
    XCTAssertEqual(Editing.run(.deleteBackward, on: "    |x"), "|x")
    XCTAssertEqual(Editing.run(.deleteBackward, on: "  x  |y"), "  x |y", "字下げの外は 1 字")
    XCTAssertEqual(Editing.run(.deleteBackward, on: "\t\t|x"), "\t|x")
  }

  func testUpAndDownRememberTheHorizontalPosition() {
    let down = EditCommand.move(.down, extending: false)
    let up = EditCommand.move(.up, extending: false)
    XCTAssertEqual(Editing.run([down, down], on: "abcd|ef\nxy\nabcdef"), "abcdef\nxy\nabcd|ef")
    XCTAssertEqual(Editing.run([down], on: "abcd|ef\nxy\nabcdef"), "abcdef\nxy|\nabcdef")
    XCTAssertEqual(Editing.run([up], on: "ab|c\nd"), "|abc\nd")
    XCTAssertEqual(Editing.run([up, down], on: "ab|c\nd"), "abc\nd|", "先頭へ行っても横位置は覚えている")
    XCTAssertEqual(Editing.run([down], on: "a\nb|cd"), "a\nbcd|")
    XCTAssertEqual(
      Editing.run([.move(.down, extending: false)], on: "a[bc]\nxyz\n"), "abc\nxyz|\n",
      "選択を畳むときは終わりから動く")
  }

  func testUpAndDownKeepTheVisualPositionInRightToLeftLines() {
    let down = EditCommand.move(.down, extending: false)
    XCTAssertEqual(Editing.run([down], on: "של|ום\nשלום"), "שלום\nשל|ום")
    XCTAssertEqual(Editing.run([down], on: "مر|حبا\nمرحبا"), "مرحبا\nمر|حبا")
    XCTAssertEqual(
      Editing.run([down, down], on: "ab של|ום cd\nx\nab שלום cd"), "ab שלום cd\nx\nab של|ום cd")
  }

  func testLineEdges() {
    XCTAssertEqual(Editing.run(.move(.home, extending: false), on: "  ab|c"), "  |abc")
    XCTAssertEqual(Editing.run(.move(.home, extending: false), on: "  |abc"), "|  abc")
    XCTAssertEqual(Editing.run(.move(.lineStart, extending: false), on: "  ab|c"), "|  abc")
    XCTAssertEqual(Editing.run(.move(.end, extending: false), on: "a|b\r\nc"), "ab|\r\nc")
    XCTAssertEqual(Editing.run(.move(.lineEnd, extending: true), on: "a|b\nc"), "a[b]\nc")
  }

  func testCollapsingAndExtending() {
    XCTAssertEqual(Editing.run(.move(.left, extending: false), on: "a[bc]d"), "a|bcd")
    XCTAssertEqual(Editing.run(.move(.right, extending: false), on: "a[bc]d"), "abc|d")
    XCTAssertEqual(Editing.run(.move(.right, extending: true), on: "a[bc]d"), "a[bcd]")
    XCTAssertEqual(Editing.run(.move(.wordLeft, extending: true), on: "foo bar|"), "foo ]bar[")
  }

  func testNewlineKeepsTheIndentation() {
    XCTAssertEqual(Editing.run(.newline(indents: true), on: "    ab|c"), "    ab\n    |c")
    XCTAssertEqual(Editing.run(.newline(indents: true), on: "  |  abc"), "  \n  |  abc")
    XCTAssertEqual(
      Editing.run(
        .newline(indents: true), on: "\t  ab|", indentation: .init(unit: 4, usesTabs: false)),
      "\t  ab\n      |")
    XCTAssertEqual(
      Editing.run(
        .newline(indents: true), on: "      ab|", indentation: .init(unit: 4, usesTabs: true)),
      "      ab\n\t  |")
    XCTAssertEqual(Editing.run(.newline(indents: false), on: "    ab|"), "    ab\n|")
  }

  func testNewlineFollowsTheDocumentLineBreak() {
    XCTAssertEqual(
      Editing.run(.newline(indents: true), on: "  ab|", lineBreak: .crlf), "  ab\r\n  |")
    XCTAssertEqual(
      Editing.run(.newline(indents: false), on: "  ab|", lineBreak: .crlf), "  ab\r\n|")
  }

  func testTabFollowsTheDocument() {
    XCTAssertEqual(Editing.run(.tab, on: "ab|c"), "ab  |c")
    XCTAssertEqual(
      Editing.run(.tab, on: "ab|c", indentation: .init(unit: 4, usesTabs: true)), "ab\t|c")
    XCTAssertEqual(Editing.run(.tab, on: "a[b]c"), "a   |c", "1 行の中の選択は、始まりから次のタブ位置までの空白に置き換える")
    XCTAssertEqual(Editing.run(.tab, on: "[ab\ncd]\n"), "[    ab\n    cd]\n")
    XCTAssertEqual(
      Editing.run(.tab, on: "[ab\ncd]\n", indentation: .init(unit: 4, usesTabs: true)),
      "[\tab\n\tcd]\n")
    XCTAssertEqual(Editing.run(.literalTab, on: "a|b"), "a\t|b")
  }

  func testTabCountsVisibleColumnsLikeVSCode() {
    XCTAssertEqual(Editing.run(.tab, on: "日本|"), "日本    |")
    XCTAssertEqual(Editing.run(.tab, on: "e\u{301}|"), "e\u{301}   |")
    XCTAssertEqual(Editing.run(.tab, on: "👨‍👩‍👧|"), "👨‍👩‍👧  |")
    XCTAssertEqual(Editing.run(.tab, on: "\tx|"), "\tx   |")
  }

  func testBacktabOutdents() {
    XCTAssertEqual(Editing.run(.backtab, on: "      a|b"), "    a|b")
    XCTAssertEqual(Editing.run(.backtab, on: "[    a\nb\n  c\n]d"), "[a\nb\nc\n]d")
    XCTAssertEqual(
      Editing.run(.backtab, on: "\t\ta|", indentation: .init(unit: 4, usesTabs: true)), "\ta|")
  }

  func testDeleteToLineEdges() {
    XCTAssertEqual(Editing.run(.deleteToLineStart, on: "ab\ncd|ef"), "ab\n|ef")
    XCTAssertEqual(Editing.run(.deleteToLineStart, on: "ab\n|cd"), "ab|cd")
    XCTAssertEqual(Editing.run(.deleteToLineStart, on: "ab\nc[d]e"), "ab\n|e", "選択は行頭から")
    XCTAssertEqual(Editing.run(.deleteToLineEnd, on: "a|bc\nd"), "a|\nd")
    XCTAssertEqual(Editing.run(.deleteToLineEnd, on: "abc|\r\nd"), "abc|d")
  }

  func testKillAppendsWhileRepeatedAndYankInsertsIt() {
    var (text, state) = Editing.parse("a|bc\ndef\n")
    var kill = "old"
    for _ in 0..<3 {
      let result = EditCommands.run(
        .kill(forward: true), state, Editing.environment(text, killBuffer: kill))
      text = result.edits.applied(to: text)
      state = result.state
      kill = result.kill ?? kill
    }
    XCTAssertEqual(Editing.render(text, state), "a|\n")
    XCTAssertEqual(kill, "bc\ndef", "続けたキルは足す（前のキルバッファは捨てる）")
    let yanked = EditCommands.run(.yank, state, Editing.environment(text, killBuffer: kill))
    XCTAssertEqual(Editing.render(yanked.edits.applied(to: text), yanked.state), "abc\ndef|\n")
    XCTAssertFalse(yanked.state.lastWasKill)
  }

  func testKillsThatRemoveNothingKeepTheKillBufferAndBreakTheChain() {
    let (end, atEnd) = Editing.parse("abc|")
    let empty = EditCommands.run(
      .kill(forward: true), atEnd, Editing.environment(end, killBuffer: "old"))
    XCTAssertNil(empty.kill, "文書の末尾の ⌃K はキルバッファをそのまま")
    XCTAssertFalse(empty.state.lastWasKill)
    var (text, state) = Editing.parse("a|bc\ndef\n")
    var kill = ""
    for command in [EditCommand.kill(forward: true), .backtab, .deleteToMark, .kill(forward: true)]
    {
      let result = EditCommands.run(command, state, Editing.environment(text, killBuffer: kill))
      text = result.edits.applied(to: text)
      state = result.state
      kill = result.kill ?? kill
    }
    XCTAssertEqual(kill, "\n", "字下げの無い行の ⇧Tab・マークの無い削除を挟めば、足さずに入れ直す")
  }

  func testTranspose() {
    XCTAssertEqual(Editing.run(.transpose, on: "ab|cd"), "acb|d")
    XCTAssertEqual(Editing.run(.transpose, on: "abc|"), "acb|")
    XCTAssertEqual(Editing.run(.transpose, on: "a👍🏽|b"), "ab👍🏽|")
    XCTAssertEqual(Editing.run(.transpose, on: "|ab"), "|ab")
    XCTAssertEqual(Editing.run(.transposeWords, on: "foo |bar"), "bar foo|")
    XCTAssertEqual(Editing.run(.transpose, on: "a[bc]d"), "a[bc]d", "選択があれば何もせず、選択は残る")
  }

  func testCaseChangesTouchTheWordOrNothing() {
    XCTAssertEqual(Editing.run(.changeCase(.upper), on: "foo ba|r"), "foo [BAR]")
    XCTAssertEqual(Editing.run(.changeCase(.capitalize), on: "[hello world]"), "[Hello World]")
    XCTAssertEqual(Editing.run(.changeCase(.upper), on: "foo  |  bar"), "foo  |  bar")
    XCTAssertEqual(Editing.run(.changeCase(.lower), on: "a  |  b"), "a  |  b")
    XCTAssertEqual(Editing.run(.changeCase(.upper), on: "straße|"), "[STRASSE]", "長さが変わる字も変えた範囲を選ぶ")
  }

  func testMark() {
    let right = EditCommand.move(.right, extending: false)
    XCTAssertEqual(Editing.run([.setMark, right, right, .selectToMark], on: "a|bcd"), "a[bc]d")
    XCTAssertEqual(
      Editing.run([.setMark, .move(.documentEnd, extending: false), .deleteToMark], on: "a|bcd"),
      "a|")
    XCTAssertEqual(
      Editing.run([.setMark, .move(.documentEnd, extending: false), .swapWithMark], on: "a|bcd"),
      "a|bcd")
  }

  func testSelectLineWordAndAll() {
    XCTAssertEqual(Editing.run(.selectLine, on: "ab\nc|d\nef"), "ab\n[cd\n]ef")
    XCTAssertEqual(Editing.run(.selectWord, on: "foo.ba|r baz"), "foo.[bar] baz")
    XCTAssertEqual(Editing.run(.selectAll, on: "a|b\ncd"), "[ab\ncd]")
  }

  func testLongLineWindowsDoNotSplitGraphemes() throws {
    let text = TextRope(String(repeating: "x😀", count: 1000))
    let left = EditCommands.wordLeft(from: 1026, text, alone: true)
    XCTAssertEqual(text.grapheme(containing: left).location, left, "⌥← は書記素の境")
    let removed = try XCTUnwrap(EditCommands.deleteWordLeftRange(Cursor(1026), text))
    XCTAssertEqual(
      text.grapheme(containing: removed.location).location, removed.location, "⌥⌫ は書記素の境から")
  }

  func testJapaneseRunsStopAtOSWordBoundaries() {
    let text = TextRope("日本語のテキストです。ok")
    XCTAssertEqual(EditCommands.wordRight(from: 0, text), 2)
    XCTAssertEqual(EditCommands.wordLeft(from: 8, text, alone: true), 4)
    XCTAssertEqual(EditCommands.wordRange(at: 5, text), NSRange(location: 4, length: 4))
    XCTAssertEqual(EditCommands.wordRight(from: 0, TextRope("foo.bar")), 3, "ASCII は区切り文字の規則のまま")
  }
}
