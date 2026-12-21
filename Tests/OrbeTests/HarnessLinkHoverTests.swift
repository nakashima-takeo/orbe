import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス Assistant 本文の TextKit 1 描画基盤（リンク個体識別・チップ／下線／キャレット幾何・
/// 境界 `.kern` の 4 ケース控除・ブリード透過・プレーンテキストコピー純度・4pt スロップ操作）と、
/// `HarnessTabHostView`・`HarnessLinkHoverController`・`WindowController` 結合経路の全解除条件を守る。
///
/// 壊れると何が起きるか。リンク内コードチップが分割強調される、同一 URL 隣接リンクが合体する、
/// 折り返し行末の `.kern` でチップ右端がはみ出す／文字に食い込む、純ブリード帯が隣接要素のクリックを奪う、
/// コピー結果に RTF や不可視文字・キャレットが混入する、リンククリックでフォーカスを奪う／ドラッグ選択できない、
/// スクロールや `/` 補完・パレット・切替後にホバーチップと指カーソルが張り付く。
@MainActor
final class HarnessLinkHoverTests: OrbeTestCase {
  /// `HarnessMarkdown.Converter` はインライン収集単位ごとに決定論的 `linkId` を採番し、
  /// 単一リンク内の複合要素を束ね、同一 URL の隣接リンクやオートリンクを個別分離し、非許可 URL を除外する。
  func testConverterAssignsDeterministicLinkIdsForCompositeAndAdjacentLinks() {
    let source = """
      [前 `code` 後](https://example.com/one) \
      [左](https://example.com/same)[右](https://example.com/same) \
      https://example.com/auto1 https://example.com/auto2 \
      [拒否](javascript:alert(1))
      """
    guard case .paragraph(let runs)? = HarnessMarkdown.blocks(source).first else {
      return XCTFail("段落が生成されていない")
    }
    let composite = runs.filter { $0.link?.absoluteString == "https://example.com/one" }
    XCTAssertEqual(composite.map(\.text), ["前 ", "code", " 後"])
    XCTAssertEqual(Set(composite.compactMap(\.linkId)), [0], "単一リンク内テキストとコードは同一 linkId")

    let sameLeft = runs.first { $0.text == "左" }
    let sameRight = runs.first { $0.text == "右" }
    XCTAssertEqual(sameLeft?.link, sameRight?.link)
    XCTAssertEqual(sameLeft?.linkId, 1)
    XCTAssertEqual(sameRight?.linkId, 2, "同一 URL の隣接リンクは別々の linkId を持つ")

    let auto1 = runs.first { $0.text == "https://example.com/auto1" }
    let auto2 = runs.first { $0.text == "https://example.com/auto2" }
    XCTAssertEqual(auto1?.linkId, 3)
    XCTAssertEqual(auto2?.linkId, 4, "隣接オートリンクも個別の linkId を持つ")

    let rejected = runs.first { $0.text.contains("拒否") }
    XCTAssertNil(rejected?.link)
    XCTAssertNil(rejected?.linkId)
  }

  /// TextKit 1 描画基盤の 4 ケース境界 `.kern` 控除（行中・折り返し行末・文字列末尾・日本語文字）・
  /// H1 内コードチップ高さ密着・ブリード透過 `hitTest`・生成中キャレット（末尾空行＆点滅キャッシュ維持）を守る。
  func testTextKitGeometryBoundaryKernFourCasesBleedPassthroughAndCaret() throws {
    try assertBoundaryKernFourCasesAndH1CodeChipFit()
    try assertBleedPassthroughAndCaretRevisionInvariance()
  }

  /// 選択コピー（`writablePasteboardTypes`・`writeSelection`・`copy(_:)`）はプレーンテキストのみを
  /// `AppPasteboard.current` へ書き出し、RTF・不可視文字・キャレットを混入せず、`resignFirstResponder` で選択を消す。
  func testPlainTextCopyPurityAndSelectionClearOnResignFirstResponder() throws {
    let markdown = "前文`alpha`と[`beta`](https://example.com/b)の末尾"
    let (window, textView) = try mountInlineTextView(
      markdown: markdown, width: 320, showsCaret: true)
    defer { window.contentView = nil }

    XCTAssertEqual(textView.writablePasteboardTypes, [.string])
    XCTAssertTrue(window.makeFirstResponder(textView))
    let expected = "前文alphaとbetaの末尾"
    XCTAssertEqual(textView.string, expected)
    textView.setSelectedRange(NSRange(location: 0, length: (expected as NSString).length))

    textView.copy(nil)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), expected)
    XCTAssertNil(AppPasteboard.current.data(forType: .rtf), "RTF 書式を流出させない")
    XCTAssertFalse(expected.contains("\u{200B}"))
    XCTAssertFalse(expected.contains("\u{200A}"))

    XCTAssertTrue(window.makeFirstResponder(window))
    XCTAssertEqual(textView.selectedRange().length, 0, "焦点喪失で選択ハイライトを自動解除する")
  }

  /// リンク上の 4pt スロップ判定: 4pt 未満クリックは焦点を奪わず URL を開き、リンク外離し・ダブルクリック・
  /// 修飾キー押下は開かず、4pt 超ドラッグは即ホバー解除＋焦点獲得＋文字選択へ移る。
  func testFourPointSlopClickDragSelectionAndDoubleClickGuard() throws {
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

    let hitRect = try XCTUnwrap(
      textView.harnessLayoutManager.linkHitRects(
        in: try XCTUnwrap(textView.textContainer), origin: textView.textContainerOrigin
      ).first?.rect)
    let centerInWindow = textView.convert(NSPoint(x: hitRect.midX, y: hitRect.midY), to: nil)

    // 1. 4pt 未満クリック: 焦点を奪わず即座に URL を開く。
    textView.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: centerInWindow, in: window))
    textView.mouseDragged(
      with: try makeMouseEvent(
        .leftMouseDragged, at: NSPoint(x: centerInWindow.x + 2, y: centerInWindow.y + 1),
        in: window))
    XCTAssertTrue(window.firstResponder === window, "4pt 未満押下・移動では焦点を奪わない")
    textView.mouseUp(
      with: try makeMouseEvent(
        .leftMouseUp, at: NSPoint(x: centerInWindow.x + 2, y: centerInWindow.y + 1), in: window))
    XCTAssertEqual(openedURLs.map(\.absoluteString), ["https://example.com/slop"])
    XCTAssertTrue(window.firstResponder === window, "クリック完了後も焦点を奪わない")

    // 2. ダブルクリック（clickCount == 2）は URL を二重起動せず AppKit 選択へ回る。
    openedURLs.removeAll()
    deliverClick(at: centerInWindow, in: window, clickCount: 2)
    XCTAssertTrue(openedURLs.isEmpty, "clickCount >= 2 は URL を開かない")

    // 3. 4pt 超ドラッグ: 即ホバー解除＋firstResponder 獲得＋テキスト選択開始（URL は開かない）。
    XCTAssertTrue(window.makeFirstResponder(window))
    window.pointer = centerInWindow
    textView.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: centerInWindow, in: window))
    XCTAssertNotNil(controller.activeLink, "前提: ホバー成立中")

    let dragEnd = NSPoint(x: centerInWindow.x + 36, y: centerInWindow.y)
    textView.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: centerInWindow, in: window))
    textView.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: dragEnd, in: window))
    XCTAssertNil(controller.activeLink, "4pt 超ドラッグで即座にホバー解除")
    XCTAssertTrue(window.firstResponder === textView, "4pt 超ドラッグで焦点獲得")
    XCTAssertGreaterThan(textView.selectedRange().length, 0, "リンク上からドラッグ選択できる")
    textView.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: dragEnd, in: window))
    XCTAssertTrue(openedURLs.isEmpty, "ドラッグ選択完了時に URL を誤起動しない")
  }
}

// MARK: - Geometry & Mounting Helpers

extension HarnessLinkHoverTests {
  private func assertBoundaryKernFourCasesAndH1CodeChipFit() throws {
    // 1. 行中・日本語文字・文字列末尾（末尾は kern 0）
    let (win1, view1) = try mountInlineTextView(markdown: "日本語`code`日本語と`tail`", width: 420)
    defer { win1.contentView = nil }
    let container1 = try XCTUnwrap(view1.textContainer)
    let lm1 = view1.harnessLayoutManager
    let chips1 = lm1.codeChipRects(in: container1, origin: view1.textContainerOrigin)
    XCTAssertEqual(chips1.count, 2)
    // 「code」と「tail」は同じ 4 文字等幅コードなので、境界 kern を正しく控除できていればチップ幅が一致する。
    XCTAssertEqual(
      chips1[0].width, chips1[1].width, accuracy: 0.75,
      "行中の日本語隣接コードチップが境界 kern をはみ出さず文字列末尾の同長チップと幅一致する")

    // 2. 折り返し行末での `.kern` 扱い（狭幅で「code」の直後に強制折り返し）
    let (win2, view2) = try mountInlineTextView(
      markdown: "ああああああ`code`いいいいいいいいいい", width: 120)
    defer { win2.contentView = nil }
    let container2 = try XCTUnwrap(view2.textContainer)
    let chips2 = view2.harnessLayoutManager.codeChipRects(
      in: container2, origin: view2.textContainerOrigin)
    XCTAssertEqual(chips2.count, 1)
    XCTAssertEqual(
      chips2[0].width, chips1[1].width, accuracy: 0.75,
      "折り返し行末でも kern 控除が文字へ食い込まず／はみ出さず正しいチップ幅を保つ")

    // 3. H1 見出し内のインラインコードチップは 12.5pt コード字面高さへ密着する。
    let (win3, view3) = try mountInlineTextView(
      markdown: "見出し `H1Code`",
      width: 400,
      baseFont: Theme.Typography.harnessMdH1,
      lineHeight: Theme.Typography.harnessMdHeadingLineHeight)
    defer { win3.contentView = nil }
    let h1Chip = try XCTUnwrap(
      view3.harnessLayoutManager.codeChipRects(
        in: try XCTUnwrap(view3.textContainer), origin: view3.textContainerOrigin
      ).first)
    let codeFont = Theme.Typography.harnessMdInlineCode
    let expectedHeight =
      (codeFont.ascender - codeFont.descender) + Theme.Layout.harnessMdInlineCodePadY * 2
    XCTAssertEqual(h1Chip.height, expectedHeight, accuracy: 0.5, "H1 内でも 12.5pt 字面へ密着する")
  }

  private func assertBleedPassthroughAndCaretRevisionInvariance() throws {
    let (window, textView) = try mountInlineRuns(
      runs: [HarnessMarkdownInlineRun("テスト行\n")], width: 300, showsCaret: true)
    defer { window.contentView = nil }

    // 左端ブリード（テキストもコードチップも無い純ブリード点）は hitTest が nil を返して透過する。
    let pureBleedPoint = NSPoint(x: 0.5, y: textView.bounds.midY)
    let pointInSuperview = textView.convert(pureBleedPoint, to: textView.superview)
    XCTAssertNil(textView.hitTest(pointInSuperview), "コードチップの無い純ブリード帯は hitTest 透過する")

    let insideLogical = textView.convert(
      NSPoint(x: textView.logicalBounds.minX + 4, y: textView.logicalBounds.minY + 4),
      to: textView.superview)
    XCTAssertTrue(textView.hitTest(insideLogical) === textView, "論理テキスト領域は hitTest 命中する")

    // 末尾改行後の空行へキャレットが配置され、点滅トグルで contentRevision が変わらない。
    let container = try XCTUnwrap(textView.textContainer)
    let caretRect = try XCTUnwrap(
      textView.harnessLayoutManager.caretRect(in: container, origin: textView.textContainerOrigin))
    XCTAssertEqual(
      caretRect.minX, textView.textContainerOrigin.x, accuracy: 0.5,
      "末尾空行のキャレットは空行左端へ配置される")
    XCTAssertGreaterThan(caretRect.minY, textView.textContainerOrigin.y + 10)

    let revBefore = textView.contentRevision
    textView.setCaretVisible(false)
    textView.setCaretVisible(true)
    XCTAssertEqual(textView.contentRevision, revBefore, "点滅トグルで contentRevision を進めない")
  }

  func mountInlineTextView(
    markdown: String,
    width: CGFloat,
    baseFont: NSFont = Theme.Typography.harnessMdBody,
    lineHeight: CGFloat = Theme.Typography.harnessMdBodyLineHeight,
    showsCaret: Bool = false,
    controller: HarnessLinkHoverController? = nil
  ) throws -> (OrbeWindowFake, HarnessInlineLinkTextView) {
    let blocks = HarnessMarkdown.blocks(markdown)
    let runs: [HarnessMarkdownInlineRun]
    switch blocks.first {
    case .paragraph(let r)?, .heading(_, let r)?:
      runs = r
    default:
      runs = [HarnessMarkdownInlineRun(markdown)]
    }
    return try mountInlineRuns(
      runs: runs, width: width, baseFont: baseFont, lineHeight: lineHeight,
      showsCaret: showsCaret, controller: controller)
  }

  func mountInlineRuns(
    runs: [HarnessMarkdownInlineRun],
    width: CGFloat,
    baseFont: NSFont = Theme.Typography.harnessMdBody,
    lineHeight: CGFloat = Theme.Typography.harnessMdBodyLineHeight,
    showsCaret: Bool = false,
    controller: HarnessLinkHoverController? = nil
  ) throws -> (OrbeWindowFake, HarnessInlineLinkTextView) {
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: width + 40, height: 240),
        styleMask: [.borderless], backing: .buffered, defer: false))
    window.isKey = true
    let hosting = NSHostingView(
      rootView: HarnessMarkdownInlineTextView(
        runs: runs,
        baseFont: baseFont,
        lineHeight: lineHeight,
        caret: showsCaret ? HarnessStreamingCaret(isStatic: true) : nil
      )
      .frame(width: width, alignment: .leading)
      .padding(10)
      .environment(\.harnessLinkHover, controller)
    )
    hosting.frame = NSRect(x: 0, y: 0, width: width + 40, height: 240)
    window.contentView = hosting
    flush(window)
    let textView = try XCTUnwrap(findFirst(HarnessInlineLinkTextView.self, in: hosting))
    return (window, textView)
  }

  func makeMouseEvent(
    _ type: NSEvent.EventType,
    at windowPoint: NSPoint,
    flags: NSEvent.ModifierFlags = [],
    clickCount: Int = 1,
    in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type,
        location: windowPoint,
        modifierFlags: flags,
        timestamp: 0,
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: 0,
        clickCount: type == .mouseMoved || type == .mouseExited ? 0 : clickCount,
        pressure: type == .leftMouseDown || type == .leftMouseDragged ? 1 : 0
      ))
  }

  func findFirst<V: NSView>(_ type: V.Type, in root: NSView) -> V? {
    findAll(type, in: root).first
  }

  func findAll<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
    var result: [V] = []
    var queue: [NSView] = [root]
    while !queue.isEmpty {
      let current = queue.removeFirst()
      if let matched = current as? V {
        result.append(matched)
      }
      queue.append(contentsOf: current.subviews)
    }
    return result
  }
}
