import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// diff の本文選択・回答の原文コピー・右クリックメニューの契約を守る。
///
/// 壊れると何が起きるか。行番号や省略行の文言がコピーに混ざる、本文が別の行の行番号や記号の横に並ぶ、生成中の
/// 回答が完成した回答としてコピーされる、右クリックで別の場所の選択が残る。
@MainActor
final class HarnessSelectionAndCopyTests: OrbeTestCase {
  private static let rowHeight = Theme.Layout.harnessDiffRowHeight
  private static let longLine = "\tlet long = " + String(repeating: "x", count: 300)
  private static let rows: [HarnessDiffRow] = [
    .context(lineNumber: 8, text: ""),
    .removed(lineNumber: 9, text: "let 旧 = \"🚀\""),
    .added(lineNumber: 9, text: longLine),
    .hunkSeparator(skippedLines: 120),
    .context(lineNumber: 123_456, text: ""),
    .added(lineNumber: 123_457, text: "end"),
    .hunkSeparator(skippedLines: 4),
  ]
  private static let bodyText = "\nlet 旧 = \"🚀\"\n\(longLine)\n\nend"

  // MARK: - diff

  /// 本文の各行は、文字サイズを変えても、省略行の前後でも、自分の記号・行番号の行と同じ高さに並ぶ。
  /// 記号・行番号・本文は 1 行ずつまとめて読み上げられる。
  func testDiffBodyLinesAlignWithTheirLineNumbersAcrossSeparators() throws {
    enableSwiftUIAccessibility()
    for percent in [100, 130] {
      let window = mount(
        diffBlock(rows: Self.rows)
          .environment(\.harnessTextMetrics, HarnessTextMetrics(percent: percent)),
        size: NSSize(width: 400, height: 200))
      let body = try XCTUnwrap(views(HarnessSelectableTextView.self, in: window).first)
      let nodes = try accessibilityNodes(in: window)
      for (label, text) in [
        ("- 9 let 旧 = \"🚀\"", "let 旧"), ("+ 9 \(Self.longLine)", "let long"),
        ("+ 123457 end", "end"),
      ] {
        let row = try XCTUnwrap(nodes.first { $0.label == label }, "読み上げる行が無い: \(label)")
        let character = (body.string as NSString).range(of: text).location
        let line = window.convertToScreen(
          body.convert(try glyphRect(of: character, in: body), to: nil))
        XCTAssertEqual(line.midY, row.frame.midY, accuracy: 1, "\(percent)% \(label)")
      }
    }
  }

  /// 全選択のコピーは本文の行だけを改行でつないだプレーンテキストになる。
  func testDiffSelectAllCopiesOnlyBodyText() throws {
    let window = mount(diffBlock(rows: Self.rows), size: NSSize(width: 400, height: 200))
    let body = try XCTUnwrap(views(HarnessSelectableTextView.self, in: window).first)
    XCTAssertTrue(window.makeFirstResponder(body))
    body.selectAll(nil)
    body.copy(nil)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), Self.bodyText)
  }

  /// 行のどこにあるタブも、省略行の直後の行でも、前後の文字を離して見せる。
  func testDiffTabsKeepSeparatingTextFarFromLineStart() throws {
    let comment = "\t// c"
    let window = mount(
      diffBlock(rows: [
        .added(lineNumber: 1, text: String(repeating: "x", count: 60) + comment),
        .added(lineNumber: 2, text: String(repeating: "\t", count: 14) + "deep"),
        .hunkSeparator(skippedLines: 3),
        .added(lineNumber: 6, text: String(repeating: "y", count: 60) + comment),
      ]), size: NSSize(width: 400, height: 200))
    let body = try XCTUnwrap(views(HarnessSelectableTextView.self, in: window).first)
    let text = body.string as NSString
    let tabs = (0..<text.length).filter { text.character(at: $0) == 0x09 }
    XCTAssertEqual(tabs.count, 16)
    for tab in tabs {
      let start = try glyphRect(of: tab, in: body).minX
      let next = try glyphRect(of: tab + 1, in: body).minX
      XCTAssertGreaterThan(next - start, 1, "位置 \(tab) のタブに幅が無い")
    }
  }

  // MARK: - 回答コピー

  /// 確定した回答は、ポインタを載せなくてもアクセシビリティから無加工の原文をコピーでき、完了がラベルに出る。
  /// 生成中の回答は、ボタンにも右クリックメニューにも原文のコピーを出さない。
  func testOnlyCommittedResponseOffersRawMarkdownCopy() throws {
    enableSwiftUIAccessibility()
    let raw = "# 見出し\n\n- `code`\r\n\n  末尾  \n"
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/Users/demo",
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .working)],
      entriesBySession: ["s1": [.message(text: raw)]],
      pendingBySession: ["s1": [.message(text: "途中")]])
    let window = mount(
      HarnessSessionStreamView(data: model.makeSessionStreamData(), liveStream: model),
      size: NSSize(width: 600, height: 400))

    let title = L10n.string(.harnessCopyResponse, .ja)
    let buttons = try accessibilityNodes(in: window).filter {
      $0.role == .button && $0.label == title
    }
    XCTAssertEqual(buttons.count, 1, "確定した回答だけがボタンを持つ")
    XCTAssertTrue(try XCTUnwrap(buttons.first).performPress())
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), raw)
    XCTAssertNotNil(
      findButton(
        titled: L10n.string(.harnessMarkdownCopied, .ja), in: try accessibilityNodes(in: window)))

    let pending = try XCTUnwrap(
      views(HarnessInlineLinkTextView.self, in: window).first { $0.string == "途中" })
    let menu = try XCTUnwrap(try contextMenu(of: pending, atCharacter: 0))
    XCTAssertEqual(menu.items.map(\.title), ["コピー"])
  }

  // MARK: - 右クリックメニュー

  /// 文字の上では語を選んでフォーカスを取り、前の場所の選択を解除する。選択の中では選択を保つ。
  func testContextMenuSelectsWordOnlyOutsideSelection() throws {
    let raw = "alpha beta gamma\n\n```\nlet code\n```"
    let window = mount(message(raw), size: NSSize(width: 400, height: 160))
    let paragraph = try XCTUnwrap(views(HarnessInlineLinkTextView.self, in: window).first)
    let code = try XCTUnwrap(
      views(HarnessSelectableTextView.self, in: window).first { $0.string.contains("let code") })
    XCTAssertTrue(window.makeFirstResponder(code))
    code.selectAll(nil)

    let menu = try XCTUnwrap(try contextMenu(of: paragraph, atCharacter: 7))
    XCTAssertTrue(window.firstResponder === paragraph)
    XCTAssertEqual(code.selectedRange().length, 0, "選択は 1 か所だけ")
    XCTAssertEqual(paragraph.selectedPlainText(), "beta")
    XCTAssertEqual(menu.items.map(\.title), ["コピー", "回答をコピー"])
    XCTAssertFalse(menu.automaticallyInsertsWritingToolsItems)

    paragraph.selectAll(nil)
    _ = try contextMenu(of: paragraph, atCharacter: 7)
    XCTAssertEqual(paragraph.selectedPlainText(), "alpha beta gamma", "選択の中では保つ")
  }

  /// メニューの「コピー」は開いた時点の選択を、「回答をコピー」はコードブロックの上でも回答全体の原文をコピーする。
  func testContextMenuCopiesSelectionAtOpenAndWholeResponse() throws {
    let raw = "段落\n\n```\nlet code\n```"
    let window = mount(message(raw), size: NSSize(width: 400, height: 160))
    let code = try XCTUnwrap(
      views(HarnessSelectableTextView.self, in: window).first { $0.string.contains("let code") })
    let menu = try XCTUnwrap(try contextMenu(of: code, atCharacter: 5))

    code.setSelectedRange(NSRange(location: 0, length: 0))
    try perform("コピー", in: menu)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), "code")
    try perform("回答をコピー", in: menu)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), raw)
  }

  /// リンクの上では選択もフォーカスも動かさず、「リンクを開く」「リンクをコピー」を先頭に出す。
  func testContextMenuOnLinkOffersOpenAndCopyWithoutMovingFocus() throws {
    let raw = "前文 [リンク](https://example.com/a) 後文"
    let window = mount(message(raw), size: NSSize(width: 400, height: 120))
    let view = try XCTUnwrap(views(HarnessInlineLinkTextView.self, in: window).first)
    let controller = HarnessLinkHoverController()
    var opened: [URL] = []
    controller.openURLHandler = { opened.append($0) }
    view.linkHoverController = controller

    let menu = try XCTUnwrap(try contextMenu(of: view, atCharacter: 4))
    XCTAssertFalse(window.firstResponder === view)
    XCTAssertEqual(view.selectedRange().length, 0)
    XCTAssertEqual(
      menu.items.map(\.title), ["リンクを開く", "リンクをコピー", "", "コピー", "回答をコピー"])
    XCTAssertEqual(
      menu.items.filter { !$0.isSeparatorItem }.map(\.isEnabled),
      [true, true, false, true])
    try perform("リンクをコピー", in: menu)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), "https://example.com/a")
    try perform("リンクを開く", in: menu)
    XCTAssertEqual(opened.map(\.absoluteString), ["https://example.com/a"])
  }

  /// diff では「コピー」だけを出し、行末より右や省略行の帯の上では選択を動かさずメニューも出さない。
  func testContextMenuInDiffIgnoresBlankAreas() throws {
    let window = mount(diffBlock(rows: Self.rows), size: NSSize(width: 400, height: 200))
    let body = try XCTUnwrap(views(HarnessSelectableTextView.self, in: window).first)
    for blank in [
      NSPoint(x: 300, y: Self.rowHeight * 5.5), NSPoint(x: 5, y: Self.rowHeight * 3.5),
    ] {
      XCTAssertNil(body.menu(for: try rightClick(body, at: blank)))
      XCTAssertEqual(body.selectedRange().length, 0)
    }
    let menu = try XCTUnwrap(
      body.menu(for: try rightClick(body, at: NSPoint(x: 5, y: Self.rowHeight * 5.5))))
    XCTAssertEqual(menu.items.map(\.title), ["コピー"])
    XCTAssertEqual(body.selectedPlainText(), "end")
  }

  // MARK: - Helpers

  private func diffBlock(rows: [HarnessDiffRow]) -> some View {
    HarnessDiffBlockView(
      path: "",
      result: HarnessDiffResult(
        rows: rows, addedCount: 0, removedCount: 0, truncatedRowCount: 0))
  }

  private func message(_ markdown: String) -> some View {
    HarnessAssistantMessageView(
      blocks: HarnessMarkdown.blocks(markdown), copySource: markdown,
      highlightStore: HarnessCodeHighlightStore(), showsStreamingCaret: false,
      isStaticPreview: true)
  }

  private func mount(_ view: some View, size: NSSize) -> OrbeWindowFake {
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
        backing: .buffered, defer: false))
    window.isKey = true
    window.contentView = NSHostingView(
      rootView: view.environment(\.localization, LocalizationStore(language: .ja))
        .frame(width: size.width, height: size.height, alignment: .topLeading))
    flush(window)
    return window
  }

  private func views<V: NSView>(_ type: V.Type, in window: NSWindow) -> [V] {
    var result: [V] = []
    var queue = [window.contentView].compactMap { $0 }
    while !queue.isEmpty {
      let view = queue.removeFirst()
      if let matched = view as? V { result.append(matched) }
      queue.append(contentsOf: view.subviews)
    }
    return result
  }

  private func contextMenu(
    of view: HarnessSelectableTextView, atCharacter character: Int
  ) throws -> NSMenu? {
    let rect = try glyphRect(of: character, in: view)
    return view.menu(for: try rightClick(view, at: NSPoint(x: rect.midX, y: rect.midY)))
  }

  private func glyphRect(
    of character: Int, in view: HarnessSelectableTextView
  ) throws -> NSRect {
    let layout = view.harnessLayoutManager
    let glyph = layout.glyphIndexForCharacter(at: character)
    let origin = view.textContainerOrigin
    return layout.boundingRect(
      forGlyphRange: NSRange(location: glyph, length: 1),
      in: try XCTUnwrap(view.textContainer)
    ).offsetBy(dx: origin.x, dy: origin.y)
  }

  private func rightClick(_ view: NSView, at point: NSPoint) throws -> NSEvent {
    let window = try XCTUnwrap(view.window)
    return try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: view.convert(point, to: nil), modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
        clickCount: 1, pressure: 1))
  }

  private func perform(_ title: String, in menu: NSMenu) throws {
    menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == title }))
  }
}
