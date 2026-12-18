import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// IME が問う座標——文字の矩形・点の下の字・範囲の文字列は NSTextView と同じ約束で答え、変換中の未確定は描く行と揃い、
/// スクロールすれば候補窓が追従する。壊れると候補窓がずれる・未確定の中のクリックが 1 字ずれる。
extension SurfaceInputMethodTests {
  /// 変換中にスクロールすれば IME に文字の座標が変わったと知らせる（候補窓が追従する）。変換中でなければ、スクロール
  /// だけでは知らせない。
  func testScrollingWhileComposingMovesTheCandidateWindow() throws {
    let opened = try open((0..<200).map { "row \($0)" }.joined(separator: "\n"))
    _ = host(opened)
    let context = fakeInputMethod(opened)
    opened.surface.scroll(toFirstLine: 50)
    XCTAssertEqual(context.invalidations, 0)
    replay([.mark("か")], on: opened)
    let composing = context.invalidations
    XCTAssertGreaterThan(composing, 0, "変換の変化でも知らせる")
    opened.surface.scroll(toFirstLine: 10)
    XCTAssertGreaterThan(context.invalidations, composing)
  }

  /// 変換中に描画スレッドだけが進める動き（なめらかな送り・端への戻り）の知らせを 1 回受けると、IME へ文字の座標が
  /// 変わったと 1 回だけ知らせる（知らせ 1 回で、位置が変わった後の道を 1 回だけ通す）。
  func testOneAdvanceFromTheRenderThreadMovesTheCandidateWindowOnce() throws {
    let opened = try open((0..<200).map { "row \($0)" }.joined(separator: "\n"))
    _ = host(opened)
    let context = fakeInputMethod(opened)
    let place = opened.stack.place
    place.reduceMotion = false
    replay([.mark("か")], on: opened)

    let glide = ScrollGlide(
      duration: 0.24, control1: CGPoint(x: 0.2, y: 0), control2: CGPoint(x: 0, y: 1))
    opened.surface.reveal(
      from: RowPosition(line: 150), to: RowPosition(line: 151), policy: .center,
      motion: .smooth(glide))
    opened.surface.flush()
    XCTAssertTrue(place.scroll.isGliding(at: CACurrentMediaTime()), "前提: 送っている")
    var before = context.invalidations
    place.scrollDidAdvance()
    XCTAssertEqual(context.invalidations, before + 1, "なめらかな送りの知らせ 1 回で 1 回")

    let now = CACurrentMediaTime() - 0.03
    place.scroll(ScrollInput(timestamp: now, delta: .zero, precise: true, phase: .began))
    opened.surface.scroll(toFirstLine: 0)
    place.scroll(
      ScrollInput(timestamp: now + 0.01, delta: SIMD2(0, 40), precise: true, phase: .changed))
    place.scroll(ScrollInput(timestamp: now + 0.02, delta: .zero, precise: true, phase: .ended))
    XCTAssertLessThan(
      place.scroll.peek(at: CACurrentMediaTime()).position.y, 0, "前提: 端を越えた所から戻っている")
    before = context.invalidations
    place.scrollDidAdvance()
    XCTAssertEqual(context.invalidations, before + 1, "端への戻りの知らせ 1 回で 1 回")
  }

  /// 変換中に本文が横だけに動いても知らせる——描画スレッドがキャレットへ横に寄せたとき（main の取引の後に動く）と、
  /// 横のホイール。どちらも先頭の行も行数も変えない。
  func testHorizontalOnlyScrollingWhileComposingMovesTheCandidateWindow() throws {
    let opened = try open(String(repeating: "x", count: 300) + "\n", wraps: false)
    _ = host(opened, size: CGSize(width: 400, height: 120))
    let context = fakeInputMethod(opened)
    opened.surface.selectedRange = NSRange(location: 300, length: 0)
    XCTAssertEqual(opened.surface.hiddenColumns, 0, "前提: 行頭が見えている")
    replay([.mark("か")], on: opened)
    let marked = context.invalidations
    let viewport = opened.surface.viewport
    _ = opened.surface.snapshot()
    pumpMain(until: { opened.surface.hiddenColumns > 0 }, "前提: 描画スレッドがキャレットへ横に寄せる")
    pumpMain(until: { context.invalidations > marked }, "横に寄せたら知らせる")
    XCTAssertEqual(opened.surface.viewport, viewport, "前提: 見えている範囲は変わらない")
    let revealed = context.invalidations
    opened.surface.placed.scroll(ScrollInput(timestamp: 0, delta: SIMD2(3, 0), precise: false))
    XCTAssertGreaterThan(context.invalidations, revealed, "横のホイールでも知らせる")
  }

  /// 読む呼び出しは NSTextView と同じく、はみ出しを切り、範囲外は nil・NSNotFound を返す。
  func testQueriesClipAndAnswerNotFound() throws {
    let opened = try open("abc\ndef\n")
    let window = host(opened)
    let client = opened.surface.placed.view
    XCTAssertEqual(client.markedRange().location, NSNotFound)
    var actual = NSRange()
    XCTAssertEqual(
      client.attributedSubstring(
        forProposedRange: NSRange(location: 6, length: 10), actualRange: &actual)?
        .string, "f\n")
    XCTAssertEqual(actual, NSRange(location: 6, length: 2))
    XCTAssertNil(
      client.attributedSubstring(
        forProposedRange: NSRange(location: 8, length: 1), actualRange: nil))
    XCTAssertNil(
      client.attributedSubstring(
        forProposedRange: NSRange(location: 1, length: 0), actualRange: nil))
    let rect = client.firstRect(
      forCharacterRange: NSRange(location: 1, length: 5), actualRange: &actual)
    XCTAssertEqual(actual, NSRange(location: 1, length: 2), "1 行目の中身で切る")
    let local = client.convert(window.convertFromScreen(rect), from: nil)
    let config = opened.surface.config
    XCTAssertEqual(local.minY, config.topInset, accuracy: 0.5)
    XCTAssertEqual(local.height, config.lineHeight, accuracy: 0.5)
    XCTAssertEqual(local.width, 2 * config.cell, accuracy: 0.5)
    func screen(_ local: CGPoint) -> NSPoint {
      window.convertPoint(toScreen: client.convert(local, to: nil))
    }
    XCTAssertEqual(client.characterIndex(for: screen(point(opened, row: 1, column: 1))), 5)
    XCTAssertEqual(
      client.characterIndex(for: screen(point(opened, row: 1, column: 1.5))), 5,
      "字の右半分でも点を含む字（次の字ではない）")
    XCTAssertGreaterThan(
      client.fractionOfDistanceThroughGlyph(for: screen(point(opened, row: 1, column: 1.5))), 0.5,
      "割合は同じ字の中の位置")
    XCTAssertEqual(
      client.characterIndex(for: screen(point(opened, row: 1, column: 5))), NSNotFound, "行末より右")
    XCTAssertEqual(
      client.characterIndex(for: screen(point(opened, row: 2, column: 0))), NSNotFound, "字の無い行")
    XCTAssertEqual(
      client.characterIndex(for: screen(CGPoint(x: point(opened, row: 0, column: 1).x, y: 500))),
      NSNotFound, "本文の外")
  }

  /// 文字の矩形と点はスクリーンの座標——窓が画面のどこにあっても、候補窓は字の位置に出る。
  func testRectsAndPointsAreInScreenCoordinates() throws {
    let opened = try open("abc\n")
    let window = host(opened)
    window.setFrameOrigin(NSPoint(x: 300, y: 200))
    let client = opened.surface.placed.view
    func screen(_ local: CGPoint) -> NSPoint {
      let inWindow = client.convert(local, to: nil)
      return NSPoint(x: window.frame.minX + inWindow.x, y: window.frame.minY + inWindow.y)
    }
    let config = opened.surface.config
    let charStart = CGPoint(x: config.columnWidth(lineCount: 2) + config.cell, y: config.topInset)
    let rect = client.firstRect(
      forCharacterRange: NSRange(location: 1, length: 1), actualRange: nil)
    XCTAssertEqual(rect.minX, screen(charStart).x, accuracy: 0.5)
    XCTAssertEqual(rect.maxY, screen(charStart).y, accuracy: 0.5, "行の上端")
    XCTAssertEqual(client.characterIndex(for: screen(point(opened, row: 0, column: 1))), 1)
  }

  /// 変換中の未確定の矩形と点の下の字は、描く行と同じ組版の位置で答える（未確定の先頭は変換の前の行から、中は未確定の
  /// 文字列から出しても、普通の字の並びでは描画と揃う）。
  func testMarkedRectsLineUpWithTheDrawnLine() throws {
    let opened = try open("let a = \n")
    let window = host(opened)
    fakeInputMethod(opened)
    let client = opened.surface.placed.view
    opened.surface.selectedRange = NSRange(location: 8, length: 0)
    replay([.mark("かなかな", selected: NSRange(location: 1, length: 2))], on: opened)
    let column = opened.surface.config.columnWidth(lineCount: 2)
    func local(_ range: NSRange) -> NSRect {
      client.convert(
        window.convertFromScreen(client.firstRect(forCharacterRange: range, actualRange: nil)),
        from: nil)
    }
    let marked = local(client.markedRange())
    XCTAssertEqual(marked.minX, column + caretX(opened, row: 0, offset: 8), accuracy: 0.5)
    XCTAssertEqual(marked.maxX, column + caretX(opened, row: 0, offset: 12), accuracy: 0.5)
    let selected = local(client.selectedRange())
    XCTAssertEqual(selected.minX, column + caretX(opened, row: 0, offset: 9), accuracy: 0.5)
    XCTAssertEqual(selected.maxX, column + caretX(opened, row: 0, offset: 11), accuracy: 0.5)
    let rightHalf = window.convertPoint(
      toScreen: client.convert(
        CGPoint(x: selected.minX + selected.width * 0.75 / 2, y: selected.midY), to: nil))
    XCTAssertEqual(client.characterIndex(for: rightHalf), 9, "未確定の字の右半分の点は、その字")
  }
}
