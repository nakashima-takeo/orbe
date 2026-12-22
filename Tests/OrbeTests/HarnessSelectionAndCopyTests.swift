import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// diff の本文選択・回答の原文コピー・右クリックメニューの契約を守る。
///
/// 壊れると何が起きるか。行番号や省略行の文言がコピーに混ざる、行番号と本文の行がずれる、生成中の回答が
/// 完成した回答としてコピーされる、右クリックで別の場所の選択が残る。
@MainActor
final class HarnessSelectionAndCopyTests: OrbeTestCase {
  private static let rowHeight = Theme.Layout.harnessDiffRowHeight
  private static let rows: [HarnessDiffRow] = [
    .context(lineNumber: 8, text: ""),
    .removed(lineNumber: 9, text: "let 旧 = \"🚀\""),
    .added(lineNumber: 9, text: "\tlet long = " + String(repeating: "x", count: 300)),
    .hunkSeparator(skippedLines: 120),
    .context(lineNumber: 123_456, text: ""),
    .added(lineNumber: 123_457, text: "end"),
    .hunkSeparator(skippedLines: 4),
  ]
  private static let bodyText =
    "\nlet 旧 = \"🚀\"\n\tlet long = " + String(repeating: "x", count: 300) + "\n\nend"

  // MARK: - diff

  /// 本文の各行は下地の行と同じ縦位置に並び、省略行の帯の分だけ空く。末尾の省略行でも本文は上端から始まる。
  func testDiffBodyLinesAlignWithBaseRowsAcrossSeparators() throws {
    let window = mount(diffBlock(rows: Self.rows), size: NSSize(width: 400, height: 200))
    let body = try XCTUnwrap(views(HarnessSelectableTextView.self, in: window).first)
    let layout = body.harnessLayoutManager
    let text = body.string as NSString

    var tops: [CGFloat] = []
    text.enumerateSubstrings(
      in: NSRange(location: 0, length: text.length),
      options: [.byParagraphs, .substringNotRequired]
    ) { _, _, enclosing, _ in
      let glyph = layout.glyphIndexForCharacter(at: enclosing.location)
      let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
      XCTAssertEqual(rect.height, Self.rowHeight, accuracy: 0.01)
      tops.append(rect.minY / Self.rowHeight)
    }
    XCTAssertEqual(tops, [0, 1, 2, 4, 5], "省略行（下地の 4 行目）の分だけ空く")

    let content = try XCTUnwrap(window.contentView)
    let frame = body.convert(body.bounds, to: content)
    let top = content.isFlipped ? frame.minY : content.bounds.height - frame.maxY
    XCTAssertEqual(top, 0, accuracy: 0.5, "末尾の省略行があっても本文は下地の上端に揃う")
    XCTAssertGreaterThan(body.frame.width, 400, "長い行は折り返さない")
  }

  /// 全選択のコピーは本文の行だけを改行でつないだ平文になる。
  func testDiffSelectAllCopiesOnlyBodyText() throws {
    let window = mount(diffBlock(rows: Self.rows), size: NSSize(width: 400, height: 200))
    let body = try XCTUnwrap(views(HarnessSelectableTextView.self, in: window).first)
    XCTAssertTrue(window.makeFirstResponder(body))
    body.selectAll(nil)
    body.copy(nil)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), Self.bodyText)
  }

  /// diff の外へドラッグを伸ばすと、diff を収める外側の縦スクロールが動く。
  func testDiffDragAutoscrollsOuterVerticalScroll() throws {
    let rows = (1...60).map { HarnessDiffRow.added(lineNumber: $0, text: "line \($0)") }
    let window = mount(
      ScrollView(.vertical) { diffBlock(rows: rows) }, size: NSSize(width: 400, height: 200))
    let body = try XCTUnwrap(views(HarnessSelectableTextView.self, in: window).first)
    let outer = try XCTUnwrap(
      views(NSScrollView.self, in: window).first {
        body.isDescendant(of: $0) && ($0.documentView?.frame.height ?? 0) > 200
          && $0.frame.height <= 200
      })
    let before = outer.contentView.bounds.origin.y
    let below = try mouse(.leftMouseDragged, at: NSPoint(x: 200, y: -40), in: window)
    XCTAssertTrue(body.autoscroll(with: below))
    XCTAssertNotEqual(outer.contentView.bounds.origin.y, before)
  }

  // MARK: - 回答コピー

  /// 確定した回答だけが無加工の原文を持ち、進行中の回答は持たない。
  func testOnlyCommittedMessagesCarryCopySource() {
    let raw = "# 見出し\n\n- `code`\r\n\n  末尾  \n"
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/Users/demo",
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .working)],
      entriesBySession: ["s1": [.message(text: raw)]],
      pendingBySession: ["s1": [.message(text: "途中")]])
    let sources = model.displayedItems.compactMap { item -> String?? in
      guard case .assistantMessage(_, let copySource) = item.kind else { return nil }
      return .some(copySource)
    }
    XCTAssertEqual(sources, [raw, nil])
  }

  /// ポインタを載せなくてもアクセシビリティから原文をコピーでき、完了がラベルに出る。進行中の回答にはボタンが無い。
  func testResponseCopyButtonCopiesMarkdownAndReportsCompletion() throws {
    enableSwiftUIAccessibility()
    let raw = "本文の **強調** と `code`"
    let title = L10n.string(.harnessCopyResponse, .ja)

    let committed = mount(message(raw, copySource: raw), size: NSSize(width: 400, height: 120))
    let button = try XCTUnwrap(findButton(titled: title, in: try accessibilityNodes(in: committed)))
    XCTAssertTrue(button.performPress())
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), raw)
    XCTAssertNotNil(
      findButton(
        titled: L10n.string(.harnessMarkdownCopied, .ja),
        in: try accessibilityNodes(in: committed)))

    let pending = mount(message(raw, copySource: nil), size: NSSize(width: 400, height: 120))
    XCTAssertNil(findButton(titled: title, in: try accessibilityNodes(in: pending)))
  }

  // MARK: - 右クリックメニュー

  /// 文字の上では語を選んでフォーカスを取り、前の場所の選択を解く。選択の中では選択を保つ。
  func testContextMenuSelectsWordOnlyOutsideSelection() throws {
    let raw = "alpha beta gamma\n\nsecond paragraph"
    let window = mount(message(raw, copySource: raw), size: NSSize(width: 400, height: 160))
    let paragraphs = views(HarnessInlineLinkTextView.self, in: window)
    let (first, second) = (try XCTUnwrap(paragraphs.first), try XCTUnwrap(paragraphs.last))
    XCTAssertTrue(window.makeFirstResponder(second))
    second.selectAll(nil)

    let menu = try XCTUnwrap(try contextMenu(of: first, atCharacter: 7))
    XCTAssertTrue(window.firstResponder === first)
    XCTAssertEqual(second.selectedRange().length, 0, "選択は 1 か所だけ")
    XCTAssertEqual(first.selectedPlainText(), "beta")
    XCTAssertEqual(menu.items.map(\.title), ["コピー", "回答をコピー"])
    XCTAssertFalse(menu.automaticallyInsertsWritingToolsItems)

    first.setSelectedRange(NSRange(location: 0, length: 0))
    try perform("コピー", in: menu)
    XCTAssertEqual(
      AppPasteboard.current.string(forType: .string), "beta", "開いた時点の選択をコピーする")
    try perform("回答をコピー", in: menu)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), raw)

    first.selectAll(nil)
    _ = try contextMenu(of: first, atCharacter: 7)
    XCTAssertEqual(first.selectedPlainText(), "alpha beta gamma", "選択の中では保つ")
  }

  /// リンクの上では選択もフォーカスも動かさず、「リンクを開く」「リンクをコピー」を先頭に出す。
  func testContextMenuOnLinkOffersOpenAndCopyWithoutMovingFocus() throws {
    let raw = "前文 [リンク](https://example.com/a) 後文"
    let window = mount(message(raw, copySource: raw), size: NSSize(width: 400, height: 120))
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

  private func message(_ markdown: String, copySource: String?) -> some View {
    HarnessAssistantMessageView(
      blocks: HarnessMarkdown.blocks(markdown), copySource: copySource,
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
    let container = try XCTUnwrap(view.textContainer)
    let glyph = view.harnessLayoutManager.glyphIndexForCharacter(at: character)
    let rect = view.harnessLayoutManager.boundingRect(
      forGlyphRange: NSRange(location: glyph, length: 1), in: container)
    let origin = view.textContainerOrigin
    return view.menu(
      for: try rightClick(view, at: NSPoint(x: origin.x + rect.midX, y: origin.y + rect.midY)))
  }

  private func rightClick(_ view: NSView, at point: NSPoint) throws -> NSEvent {
    try mouse(
      .rightMouseDown, at: view.convert(point, to: nil), in: try XCTUnwrap(view.window))
  }

  private func mouse(
    _ type: NSEvent.EventType, at location: NSPoint, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: location, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
        pressure: 1))
  }

  private func perform(_ title: String, in menu: NSMenu) throws {
    menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == title }))
  }
}
