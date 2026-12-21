import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス Assistant 本文の TextKit 1 描画基盤（リンク個体識別・チップ／下線／キャレット幾何・
/// 境界 `.kern` の 4 ケース控除・ブリード透過・実幅フィット・プレーンテキストコピー純度・
/// 単一選択・コードブロック描画・4pt スロップ操作）と、`HarnessTabHostView`・
/// `HarnessLinkHoverController`・`WindowController` 結合経路の全解除・カーソル復帰契約を守る。
///
/// 壊れると何が起きるか。リンク内コードチップが分割強調される、同一 URL 隣接リンクが合体する、
/// 折り返し行末や日本語境界の `.kern` でチップ右端がズレる、純ブリード帯が隣接クリックを奪う、
/// コピー結果に RTF や不可視文字・キャレットが混入する、複数ブロックに選択が残る、
/// リンククリックでフォーカスを奪う／ドラッグ選択できない、遷移やスクロール後にホバーと指カーソルが張り付く。
@MainActor
final class HarnessLinkHoverTests: OrbeTestCase {
  /// `HarnessMarkdown.Converter` は複合リンク（テキスト＋コード）を同一リンク個体へ束ね、
  /// 同一 URL の隣接リンク・隣接オートリンクを別個体へ分離し、IDN／非 ASCII パスを正規化し、
  /// 非許可 URL を除外する（再変換でも決定論的）。
  func testConverterAssignsLinkIdentityForCompositeAdjacentAndNormalizedLinks() {
    let source = """
      [前 `code` 後](https://example.com/one) \
      [左](https://example.com/same)[右](https://example.com/same) \
      https://example.com/auto1 https://example.com/auto2 \
      [国際](https://例え.jp/テスト) \
      [拒否](javascript:alert(1))
      """
    let firstBlocks = HarnessMarkdown.blocks(source)
    XCTAssertEqual(firstBlocks, HarnessMarkdown.blocks(source), "同一入力で決定論的に同一結果を返す")
    guard case .paragraph(let runs)? = firstBlocks.first else {
      return XCTFail("段落が生成されていない")
    }

    let composite = runs.filter { $0.link?.absoluteString == "https://example.com/one" }
    XCTAssertEqual(composite.map(\.text), ["前 ", "code", " 後"])
    let compositeIds = Set(composite.compactMap(\.linkId))
    XCTAssertEqual(compositeIds.count, 1, "単一リンク内テキストとコードは同一 linkId へ束ねる")

    let sameLeft = runs.first { $0.text == "左" }
    let sameRight = runs.first { $0.text == "右" }
    XCTAssertEqual(sameLeft?.link, sameRight?.link)
    XCTAssertNotNil(sameLeft?.linkId)
    XCTAssertNotNil(sameRight?.linkId)
    XCTAssertNotEqual(sameLeft?.linkId, sameRight?.linkId, "同一 URL の隣接リンクは別個体へ分離する")

    let auto1 = runs.first { $0.text == "https://example.com/auto1" }
    let auto2 = runs.first { $0.text == "https://example.com/auto2" }
    XCTAssertNotNil(auto1?.linkId)
    XCTAssertNotNil(auto2?.linkId)
    XCTAssertNotEqual(auto1?.linkId, auto2?.linkId, "隣接オートリンクも別個体へ分離する")

    let idn = runs.first { $0.text == "国際" }
    XCTAssertEqual(
      idn?.link?.absoluteString, "https://xn--r8jz45g.jp/%E3%83%86%E3%82%B9%E3%83%88",
      "IDN と非 ASCII パスを正規化 URL として保持する")

    let rejected = runs.first { $0.text.contains("拒否") }
    XCTAssertNil(rejected?.link)
    XCTAssertNil(rejected?.linkId)
  }

  /// TextKit 1 描画基盤の 4 ケース境界 `.kern` 控除（行中・折り返し行末・文字列末尾・日本語末尾コードチップ）と、
  /// H1 見出し内コードチップが H1 行高へ膨らまず本文チップと同じ高さに密着することを守る。
  func testTextKitGeometryBoundaryKernFourCasesAndH1CodeChipFit() throws {
    // 1. 行中（日本語隣接）と文字列末尾の同長コードチップ幅が一致する。
    let (win1, view1) = try mountInlineTextView(markdown: "日本語`code`日本語と`tail`", width: 420)
    defer { win1.contentView = nil }
    let chips1 = try codeChipRects(in: view1)
    XCTAssertEqual(chips1.count, 2)
    XCTAssertEqual(
      chips1[0].width, chips1[1].width, accuracy: 0.75,
      "行中の日本語隣接コードチップが境界 kern をはみ出さず文字列末尾と同幅になる")

    // 2. 折り返し行末: 実際に 2 行以上へ折り返され、かつチップが 1 行目末尾にある状態で幅一致する。
    let (win2, view2) = try mountInlineTextView(
      markdown: "ああああああ`code`いいいいいいいいいい", width: 128)
    defer { win2.contentView = nil }
    let chips2 = try codeChipRects(in: view2)
    XCTAssertEqual(chips2.count, 1)
    try assertChipIsAtWrappedFirstLineEnd(chip: chips2[0], in: view2, tailNeedle: "い")
    XCTAssertEqual(
      chips2[0].width, chips1[1].width, accuracy: 0.75,
      "折り返し行末でも kern 控除が文字へ食い込まず／はみ出さず正しいチップ幅を保つ")

    // 3. 日本語末尾コードチップ（行中 vs 文字列末尾）も境界 kern を正しく控除する。
    let (win3, view3) = try mountInlineTextView(markdown: "`日本語`後ろと`日本語`", width: 420)
    defer { win3.contentView = nil }
    let chips3 = try codeChipRects(in: view3)
    XCTAssertEqual(chips3.count, 2)
    XCTAssertEqual(
      chips3[0].width, chips3[1].width, accuracy: 0.75,
      "日本語末尾のコードチップでも境界 kern が右端へ漏れない")

    // 4. H1 見出し内のコードチップは H1 行高へ膨らまず本文コードチップと同じ高さに密着する。
    let (win4, view4) = try mountInlineTextView(
      markdown: "見出し `H1Code`",
      width: 400,
      baseFont: Theme.Typography.harnessMdH1,
      lineHeight: Theme.Typography.harnessMdHeadingLineHeight)
    defer { win4.contentView = nil }
    let h1Chip = try XCTUnwrap(try codeChipRects(in: view4).first)
    XCTAssertEqual(
      h1Chip.height, chips1[0].height, accuracy: 0.5,
      "H1 見出し内でも本文と同じ 12.5pt コードチップ高さに密着する")
    let h1LineHeight =
      Theme.Typography.harnessMdH1.pointSize * Theme.Typography.harnessMdHeadingLineHeight
    XCTAssertLessThan(h1Chip.height, h1LineHeight - 4, "H1 行高へ引き伸ばされない")
  }

  /// 純ブリード帯の `hitTest` 透過と行頭コード／リンクチップ左ブリードの `hitTest` 命中、
  /// 短い段落の実幅フィット、生成中キャレット配置（通常末尾／チップ末尾／末尾空行）と点滅中の選択維持を守る。
  func testBleedPassthroughFitWidthAndStreamingCaretGeometry() throws {
    // 1. 純ブリード透過・論理領域命中・短い段落の実幅フィット。
    let (winPlain, plainView) = try mountInlineRuns(
      runs: [HarnessMarkdownInlineRun("短い文")], width: 420, showsCaret: true)
    defer { winPlain.contentView = nil }
    XCTAssertLessThan(
      plainView.logicalBounds.width, 160,
      "短い段落は提案幅 420pt まで膨張せず実幅へフィットする")
    XCTAssertNil(
      hitTestLocal(NSPoint(x: 0.5, y: plainView.bounds.midY), in: plainView),
      "コードチップの無い純ブリード帯は hitTest 透過する")
    XCTAssertTrue(
      hitTestLocal(
        NSPoint(x: plainView.logicalBounds.minX + 4, y: plainView.logicalBounds.midY),
        in: plainView) === plainView,
      "論理テキスト領域は hitTest 命中する")

    // 2. 対の陽性確認: 行頭コードチップと行頭リンクチップの左ブリード帯は hitTest 命中する。
    for md in ["`lead`本文", "[`lead`](https://example.com)本文"] {
      let (winLead, leadView) = try mountInlineTextView(markdown: md, width: 300)
      defer { winLead.contentView = nil }
      XCTAssertTrue(
        hitTestLocal(NSPoint(x: 1.5, y: leadView.bounds.midY), in: leadView) === leadView,
        "行頭コード／リンクチップの左パディング帯は hitTest 命中する: \(md)")
    }

    // 3. キャレット幾何（コードチップ末尾の右余白・末尾空行）と点滅トグル中のテキスト選択維持。
    try assertCaretGeometryAndSelectionSurvivalOnBlink()
  }

  /// 選択コピー（`copy(_:)`・`writeSelection`）は本文・コードブロック双方で純粋なプレーンテキストのみを出し、
  /// 別ブロックへ選択を移すと前ブロックの選択を自動解除し、コードブロックは長行横スクロール幅と末尾空行キャレットを保つ。
  func testPlainTextCopyPuritySingleSelectionAndCodeBlockBehavior() throws {
    try assertInlineCopyPurityAndSingleBlockSelection()
    try assertCodeBlockHorizontalScrollCaretAndCopyPurity()
  }

  /// リンク上の 4pt スロップ判定: 4pt 未満同一リンク離しは焦点を奪わず開き、リンク外離し・修飾キー・
  /// ダブルクリック（実選択へ回る）・内容更新で保留破棄された後続離しでは開かず、4pt 超ドラッグで選択へ移る。
  func testFourPointSlopClickDragSelectionAndGuards() throws {
    let controller = HarnessLinkHoverController()
    var openedURLs: [URL] = []
    controller.openURLHandler = { openedURLs.append($0) }

    let (window, textView) = try mountInlineTextView(
      markdown: "本文 [リンク文字列テスト](https://example.com/slop) の後ろ",
      width: 400,
      controller: controller)
    defer { window.contentView = nil }
    placeOffscreen(window)
    XCTAssertTrue(window.makeFirstResponder(window))

    let hitRect = try XCTUnwrap(try firstLinkHitRect(in: textView))
    let center = textView.convert(NSPoint(x: hitRect.midX, y: hitRect.midY), to: nil)

    // 1. 4pt 未満クリック（実イベント配送・同一リンク上）: 焦点を奪わず URL を開く。
    deliverClick(at: center, in: window)
    XCTAssertEqual(openedURLs.map(\.absoluteString), ["https://example.com/slop"])
    XCTAssertTrue(window.firstResponder === window, "4pt 未満クリックは焦点を奪わない")

    // 2. ガード群（リンク外離し・修飾キー・ダブルクリック実選択・内容更新での保留破棄・4pt 超ドラッグ）。
    try assertLinkClickGuardsAndDragSelection(
      window: window, textView: textView, controller: controller, hitRect: hitRect,
      openedURLs: { openedURLs }, clearOpened: { openedURLs.removeAll() })
  }
}

// MARK: - Geometry, Copy & Interaction Helpers

extension HarnessLinkHoverTests {
  private func assertChipIsAtWrappedFirstLineEnd(
    chip: NSRect, in textView: HarnessInlineLinkTextView, tailNeedle: String
  ) throws {
    let container = try XCTUnwrap(textView.textContainer)
    let lm = textView.harnessLayoutManager
    lm.ensureLayout(for: container)
    let lineRects = allLineFragmentRects(in: lm)
    XCTAssertGreaterThanOrEqual(lineRects.count, 2, "前提: 折り返されて 2 行以上になっている")
    let firstLineBottom = textView.textContainerOrigin.y + lineRects[0].maxY
    XCTAssertLessThan(chip.midY, firstLineBottom, "前提: チップが 1 行目にある")
    let tailRange = (textView.string as NSString).range(of: tailNeedle)
    XCTAssertNotEqual(tailRange.location, NSNotFound)
    let tailGlyph = lm.glyphIndexForCharacter(at: tailRange.location)
    let tailLineRect = lm.lineFragmentRect(forGlyphAt: tailGlyph, effectiveRange: nil)
    XCTAssertGreaterThan(
      tailLineRect.minY, lineRects[0].minY, "前提: チップ直後の文字が 2 行目へ折り返されている")
  }

  private func assertCaretGeometryAndSelectionSurvivalOnBlink() throws {
    let (winCode, codeTailView) = try mountInlineTextView(
      markdown: "`abcd`", width: 300, showsCaret: true)
    defer { winCode.contentView = nil }
    let chip = try XCTUnwrap(try codeChipRects(in: codeTailView).first)
    let codeCaret = try XCTUnwrap(
      codeTailView.harnessLayoutManager.caretRect(
        in: try XCTUnwrap(codeTailView.textContainer), origin: codeTailView.textContainerOrigin))
    XCTAssertGreaterThanOrEqual(
      codeCaret.minX, chip.maxX + Theme.Layout.harnessStreamCaretLeadingGap - 0.5,
      "コードチップ末尾キャレットはチップ右枠の外側へ配置される")

    let (window, textView) = try mountInlineRuns(
      runs: [HarnessMarkdownInlineRun("テスト行\n")], width: 300, showsCaret: true)
    defer { window.contentView = nil }
    let caretRect = try XCTUnwrap(
      textView.harnessLayoutManager.caretRect(
        in: try XCTUnwrap(textView.textContainer), origin: textView.textContainerOrigin))
    XCTAssertEqual(
      caretRect.minX, textView.textContainerOrigin.x, accuracy: 0.5,
      "末尾空行のキャレットは空行左端へ配置される")
    XCTAssertGreaterThan(caretRect.minY, textView.textContainerOrigin.y + 10)

    XCTAssertTrue(window.makeFirstResponder(textView))
    let selection = NSRange(location: 0, length: 3)
    textView.setSelectedRange(selection)
    textView.setCaretVisible(false)
    textView.setCaretVisible(true)
    XCTAssertEqual(textView.selectedRange(), selection, "点滅トグルで進行中のテキスト選択を破壊しない")
  }

  private func assertInlineCopyPurityAndSingleBlockSelection() throws {
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 280),
        styleMask: [.borderless], backing: .buffered, defer: false))
    window.isKey = true
    let markdown = "前文`alpha`と[`beta`](https://example.com/b)の末尾\n\n二つ目の段落テキスト"
    let hosting = NSHostingView(
      rootView: HarnessMarkdownView(
        blocks: HarnessMarkdown.blocks(markdown),
        highlightStore: HarnessCodeHighlightStore(), showsStreamingCaret: true,
        isStaticPreview: true
      )
      .frame(width: 360)
      .padding(10))
    hosting.frame = NSRect(x: 0, y: 0, width: 400, height: 280)
    window.contentView = hosting
    defer { window.contentView = nil }
    flush(window)

    let views = findAll(HarnessInlineLinkTextView.self, in: hosting)
    XCTAssertEqual(views.count, 2, "前提: 2 つの段落テキストビューがある")
    let (first, second) = (views[0], views[1])

    let expected = "前文alphaとbetaの末尾"
    XCTAssertTrue(window.makeFirstResponder(first))
    first.setSelectedRange(NSRange(location: 0, length: (first.string as NSString).length))
    first.copy(nil)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), expected)
    XCTAssertNil(AppPasteboard.current.data(forType: .rtf), "RTF 書式を流出させない")

    let isolatedBoard = NSPasteboard(
      name: NSPasteboard.Name("dev.orbe.tests.harness-copy.\(UUID().uuidString)"))
    defer { isolatedBoard.releaseGlobally() }
    isolatedBoard.clearContents()
    XCTAssertFalse(first.writeSelection(to: isolatedBoard, type: .rtf), "RTF 書き出しを拒否する")
    XCTAssertTrue(first.writeSelection(to: isolatedBoard, type: .string), "プレーン文字列を受理する")
    XCTAssertEqual(isolatedBoard.string(forType: .string), expected)

    XCTAssertTrue(window.makeFirstResponder(second))
    second.setSelectedRange(NSRange(location: 0, length: 4))
    XCTAssertEqual(first.selectedRange().length, 0, "別ブロック選択で前ブロックの選択を自動解除する")
    XCTAssertEqual(second.selectedRange().length, 4)
  }

  private func assertCodeBlockHorizontalScrollCaretAndCopyPurity() throws {
    let longLine = "let longValue = \"" + String(repeating: "x", count: 120) + "\"\n"
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 340, height: 220),
        styleMask: [.borderless], backing: .buffered, defer: false))
    window.isKey = true
    let hosting = NSHostingView(
      rootView: HarnessMarkdownCodeBlockView(
        language: "swift", code: longLine, highlightStore: HarnessCodeHighlightStore(),
        isStreamingTail: true, isStaticPreview: true,
        caret: HarnessStreamingCaret(isStatic: true)
      )
      .frame(width: 320))
    hosting.frame = NSRect(x: 0, y: 0, width: 340, height: 220)
    window.contentView = hosting
    defer { window.contentView = nil }
    flush(window)

    let codeView = try XCTUnwrap(findFirst(HarnessSelectableTextView.self, in: hosting))
    XCTAssertGreaterThan(codeView.bounds.width, 320, "長行コードブロックは折り返さず横スクロール幅へ広がる")
    let caret = try XCTUnwrap(
      codeView.harnessLayoutManager.caretRect(
        in: try XCTUnwrap(codeView.textContainer), origin: codeView.textContainerOrigin))
    XCTAssertGreaterThan(caret.minY, codeView.textContainerOrigin.y + 10, "末尾空行へキャレットを置く")

    XCTAssertTrue(window.makeFirstResponder(codeView))
    codeView.setSelectedRange(NSRange(location: 0, length: (codeView.string as NSString).length))
    codeView.copy(nil)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), longLine)
    XCTAssertNil(AppPasteboard.current.data(forType: .rtf), "コードブロックも RTF を流出させない")
  }

  // swiftlint:disable:next function_parameter_count
  private func assertLinkClickGuardsAndDragSelection(
    window: OrbeWindowFake,
    textView: HarnessInlineLinkTextView,
    controller: HarnessLinkHoverController,
    hitRect: NSRect,
    openedURLs: () -> [URL],
    clearOpened: () -> Void
  ) throws {
    let center = textView.convert(NSPoint(x: hitRect.midX, y: hitRect.midY), to: nil)

    // 1. 4pt 未満でもリンク外で離した mouseUp は URL を開かない。
    clearOpened()
    let nearRightEdge = textView.convert(NSPoint(x: hitRect.maxX - 1, y: hitRect.midY), to: nil)
    let justOutside = textView.convert(NSPoint(x: hitRect.maxX + 1.5, y: hitRect.midY), to: nil)
    textView.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: nearRightEdge, in: window))
    textView.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: justOutside, in: window))
    XCTAssertTrue(openedURLs().isEmpty, "リンク外で離したクリックでは URL を開かない")

    // 2. 選択修飾キー（⇧）付きクリックは URL を開かない（AppKit 追跡ループ経由）。
    deliverClick(at: center, in: window, modifierFlags: [.shift])
    XCTAssertTrue(openedURLs().isEmpty, "選択修飾キー付きクリックは URL を開かない")

    // 3. ダブルクリック（clickCount == 2）は URL を二重起動せず実際にテキスト選択する。
    deliverClick(at: center, in: window, clickCount: 2)
    XCTAssertTrue(openedURLs().isEmpty, "clickCount >= 2 は URL を開かない")
    XCTAssertGreaterThan(textView.selectedRange().length, 0, "ダブルクリックで語選択が成立する")

    // 4. 押下保留中に内容が差し替わると保留が破棄され、後続 mouseUp で旧 URL を誤起動しない。
    XCTAssertTrue(window.makeFirstResponder(window))
    textView.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: center, in: window))
    updateMountedInlineMarkdown(
      "本文 [別リンク文字列](https://example.com/updated) の後ろ",
      in: window, width: 400, controller: controller)
    textView.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: center, in: window))
    XCTAssertTrue(openedURLs().isEmpty, "内容更新後の mouseUp で旧 URL を誤起動しない")
    updateMountedInlineMarkdown(
      "本文 [リンク文字列テスト](https://example.com/slop) の後ろ",
      in: window, width: 400, controller: controller)

    // 5. 4pt 超ドラッグ: 即ホバー解除＋firstResponder 獲得＋文字選択開始（URL は開かない）。
    window.pointer = center
    textView.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: center, in: window))
    XCTAssertNotNil(controller.activeLink, "前提: ホバー成立中")
    let dragEnd = NSPoint(x: center.x + 36, y: center.y)
    textView.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: center, in: window))
    textView.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: dragEnd, in: window))
    XCTAssertNil(controller.activeLink, "4pt 超ドラッグで即座にホバー解除")
    XCTAssertTrue(window.firstResponder === textView, "4pt 超ドラッグで焦点獲得")
    XCTAssertGreaterThan(textView.selectedRange().length, 0, "リンク上からドラッグ選択できる")
    textView.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: dragEnd, in: window))
    XCTAssertTrue(openedURLs().isEmpty, "ドラッグ選択完了時に URL を誤起動しない")
  }
}
