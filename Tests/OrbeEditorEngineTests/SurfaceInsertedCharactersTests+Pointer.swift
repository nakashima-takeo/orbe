import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 差し込んだ字の上の当たりと、IME が問う位置。壊れると、差し込みの後ろの字を押すと差し込みの字数ぶん先の字が選ばれる・消えた字を
/// ダブルクリックすると無関係な語が選ばれる・URL の途中の消えた字を ⌘クリックすると URL が開く・候補窓が差し込みの幅だけ
/// 左に出る。
extension SurfaceInsertedCharactersTests {
  /// 行 0 の列 3 の前に「XYZXYZ」を差し込んだ「abcdef」の面。
  private func inserted() throws -> Opened {
    try opened("abcdef\n", source: ["XYZXYZ"], inserting(0..<6, ofLine: 0, at: 3..<3, line: 0))
  }

  /// 行 0 の描いた桁 `column`（半角）の点（view の座標）。
  private func spot(_ opened: Opened, column: CGFloat) -> CGPoint {
    let config = opened.surface.config
    return CGPoint(
      x: opened.surface.surfaceLayout.column + (column + 0.3) * config.cell,
      y: config.topInset + 0.5 * config.lineHeight)
  }

  private func click(_ opened: Opened, atColumn column: CGFloat) throws {
    let at = spot(opened, column: column)
    try mouse(opened, .leftMouseDown, at: at)
    try mouse(opened, .leftMouseUp, at: at)
  }

  /// 差し込んだ字の上を押すと、左半分なら前、右半分なら後ろにキャレットが立つ。その上に、選べる字は無い。
  func testClickingAnInsertionPlacesTheCaretAtItsNearerEnd() throws {
    let opened = try inserted()
    let surface = opened.surface
    struct Case {
      let column: CGFloat
      let cursor: Cursor
      /// 点の下の字。
      var character: Int?
    }
    let cases = [
      Case(column: 2, cursor: Cursor(2), character: 2),
      Case(column: 3, cursor: Cursor(3, upstream: true)),
      Case(column: 5, cursor: Cursor(3, upstream: true)),
      Case(column: 6, cursor: Cursor(3)), Case(column: 8, cursor: Cursor(3)),
      Case(column: 9, cursor: Cursor(3), character: 3),
      Case(column: 11, cursor: Cursor(5), character: 5),
    ]
    for sample in cases {
      let label = "桁 \(sample.column)"
      try click(opened, atColumn: sample.column)
      XCTAssertEqual(surface.editor.state.cursors.primary, sample.cursor, label)
      XCTAssertEqual(
        surface.character(at: spot(opened, column: sample.column))?.location,
        sample.character, label)
    }
  }

  /// 差し込んだ字の上の右クリックは、左のボタンで押したときと同じ所にキャレットを置き、選択の中なら選択を保つ。後ろの字を押しても、
  /// 差し込みの字数ぶんずれない。
  func testRightClickingAnInsertionPlacesTheCaretLikeALeftClick() throws {
    let opened = try inserted()
    let (surface, host) = (opened.surface, RecordingHost())
    surface.host = host
    let view = surface.placed.view
    func rightClick(_ column: CGFloat) throws {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: .rightMouseDown, location: view.convert(spot(opened, column: column), to: nil),
          modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      _ = try XCTUnwrap(view.menu(for: event), "桁 \(column) でメニューが出る")
    }
    for column in [CGFloat(2), 3, 5, 6, 8, 9, 11] {
      try click(opened, atColumn: column)
      let clicked = surface.editor.state.cursors.primary
      surface.selectedRange = NSRange(location: 0, length: 0)
      try rightClick(column)
      XCTAssertEqual(surface.editor.state.cursors.primary, clicked, "桁 \(column)")
    }
    let selection = NSRange(location: 1, length: 4)
    surface.selectedRange = selection
    for column in [CGFloat(4), 7] {
      try rightClick(column)
      XCTAssertEqual(surface.selectedRange, selection, "選択の中の桁 \(column)")
    }
  }

  /// 差し込んだ字の上のダブルクリックは、1 回押したときと同じ所にキャレットを置くだけで、⌥ なら足すだけ。トリプルクリックは行を、
  /// 差し込みの隣の字のダブルクリックは語を選ぶ。
  func testDoubleClickingAnInsertionSelectsNothing() throws {
    let opened = try opened(
      "abc def\nnext\n", source: ["XYZXYZ"], inserting(0..<6, ofLine: 0, at: 4..<4, line: 0))
    let editor = opened.surface.editor
    func press(_ column: CGFloat, clicks: Int, _ flags: NSEvent.ModifierFlags = []) throws {
      for count in 1...clicks {
        let at = spot(opened, column: column)
        try mouse(opened, .leftMouseDown, at: at, clicks: count, flags: flags)
        try mouse(opened, .leftMouseUp, at: at, clicks: count, flags: flags)
      }
    }
    for column in [CGFloat(4), 6, 7, 9] {
      try press(column, clicks: 1)
      let single = editor.state.cursors
      try press(column, clicks: 2)
      XCTAssertEqual(editor.state.cursors, single, "桁 \(column)")
      XCTAssertEqual(single.primary.selection, NSRange(location: 4, length: 0), "桁 \(column)")
    }
    opened.surface.selectedRange = NSRange(location: 9, length: 0)
    try press(7, clicks: 2, .option)
    XCTAssertEqual(
      editor.state.cursors.selections,
      [NSRange(location: 9, length: 0), NSRange(location: 4, length: 0)], "⌥")
    opened.surface.selectedRange = NSRange(location: 9, length: 0)
    try press(7, clicks: 3)
    XCTAssertEqual(
      editor.state.cursors.primary.selection, NSRange(location: 0, length: 8), "トリプルクリック")
    try press(10, clicks: 2)
    XCTAssertEqual(
      editor.state.cursors.primary.selection, NSRange(location: 4, length: 3), "隣の字の語")
  }

  /// URL の途中の差し込みの上は URL ではなく、その前後は 1 つの URL のまま。
  func testAnInsertionInsideALinkIsNotTheLink() throws {
    let url = "https://example.com/path"
    let opened = try open("a \(url) b\n", name: "a.txt")
    _ = host(opened)
    let source = InsertedText()
    _ = source.lines(["old"])
    opened.surface.setPresentation(
      inline,
      rows: SurfaceRows(
        sources: [source],
        insertedCharacters: inserting(0..<3, ofLine: 0, at: 10..<10, line: 0)))
    let hit = { (column: CGFloat) in
      opened.surface.link(at: self.spot(opened, column: column))
    }
    let link = MetalTextSurface.LinkHit(
      row: 0, range: NSRange(location: 2, length: url.utf16.count), raw: url)
    XCTAssertEqual([9, 10, 12, 13, 28].map(hit), [link, nil, nil, link, link])
    XCTAssertNil(hit(29), "後ろの空白")
  }

  /// 未確定は差し込みの後ろから始まり、その矩形と点の下の字も同じ所を答える。未確定の途中に差し込みがあれば、矩形はそれを含む。
  func testTheInputMethodSeesTheMarkedTextBehindTheInsertion() throws {
    let opened = try inserted()
    let window = try XCTUnwrap(opened.surface.placed.view.window)
    fakeInputMethod(opened)
    let client = opened.surface.placed.view
    let config = opened.surface.config
    let left = opened.surface.surfaceLayout.column
    func columns(_ range: NSRange) -> [CGFloat] {
      let rect = client.convert(
        window.convertFromScreen(client.firstRect(forCharacterRange: range, actualRange: nil)),
        from: nil)
      return [rect.minX, rect.maxX].map { (($0 - left) / config.cell * 10).rounded() / 10 }
    }
    func character(_ column: CGFloat) -> Int {
      client.characterIndex(
        for: window.convertPoint(
          toScreen: client.convert(spot(opened, column: column), to: nil)))
    }
    opened.surface.selectedRange = NSRange(location: 3, length: 0)
    replay([.mark("wx")], on: opened)
    XCTAssertNotNil(opened.surface.bodySite.markedLine, "前提: 未確定だけを組んで答える")
    XCTAssertEqual(columns(client.markedRange()), [9, 11])
    XCTAssertEqual([2, 5, 9, 10, 11].map(character), [2, NSNotFound, 3, 4, 5])
    replay([.insert("wx")], on: opened)

    replay([.mark("bcw", replacement: NSRange(location: 1, length: 3))], on: opened)
    XCTAssertEqual(text(opened.document), "abcwxdef\n", "前提: 本文は変わらない")
    XCTAssertNil(opened.surface.bodySite.markedLine)
    XCTAssertEqual(columns(client.markedRange()), [1, 10])
    XCTAssertEqual([1, 5, 9, 10].map(character), [1, NSNotFound, 3, 4])
  }

  /// 折り返しに依らない操作の列を、差し込みの有る面と無い面に送ると、本文・カーソル・undo・コピーする字が同じになる。
  func testOperationsActTheSameWithAndWithoutInsertions() throws {
    let commands: [EditCommand] = [
      .insert("a"), .insert("日本"), .newline(indents: true), .tab, .deleteBackward, .deleteForward,
      .deleteWordBackward, .kill(forward: true), .yank, .transpose, .addNextOccurrence, .cancel,
      .move(.left, extending: false), .move(.right, extending: true),
      .move(.wordLeft, extending: true), .move(.wordRight, extending: false),
      .move(.lineEnd, extending: false), .move(.lineStart, extending: true),
      .move(.paragraphForward, extending: false), .selectLine, .selectWord,
    ]
    var generator = SplitMix(seed: 0x63)
    let body = (0..<8).map { _ in line(&generator) }.joined(separator: "\n")
    let source = (0..<6).map { _ in line(&generator) }
    let plain = try opened(body, source: source)
    let opened = try opened(body, source: source)
    let texts = opened.surface.inserted.map(\.content.text)
    for step in 0..<400 {
      if step % 10 == 0 {
        opened.surface.setInsertedCharacters(
          InsertedCharacters(document: rows(opened.document.text, texts, &generator)))
      }
      if step % 3 == 0 {
        let offset = Int.random(in: 0...opened.document.text.length, using: &generator)
        for each in [plain, opened] {
          each.surface.selectedRange = NSRange(location: offset, length: 0)
        }
      }
      let command = commands.randomElement(using: &generator)!
      for each in [plain, opened] { each.surface.editor.perform(command) }
      XCTAssertEqual(text(opened.document), text(plain.document), "\(step): \(command)")
      XCTAssertEqual(
        opened.surface.editor.state.cursors.selections,
        plain.surface.editor.state.cursors.selections, "\(step): \(command)")
    }
    let last = text(plain.document)
    for each in [plain, opened] {
      let board = privatePasteboard(each)
      each.surface.placed.view.selectAll(nil)
      each.surface.placed.view.copy(nil)
      XCTAssertEqual(board.string(forType: .string), last)
      while each.surface.placed.view.undoManager?.canUndo == true {
        each.surface.placed.view.undoManager?.undo()
      }
      XCTAssertEqual(text(each.document), body)
    }
  }
}
