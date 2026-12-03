import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 畳みの帯——帯の有無と高さ、押下、ホバー、描く色と、畳んだ高さの累計を変わった畳みの分だけ読み直すこと。壊れると、帯が
/// 空の畳みに出る・帯を押しても開かない・並列の片側だけが強調される・帯の下の行の位置が打鍵の後にずれる。
extension SurfaceFoldsTests {
  /// 帯の上端から 5pt 下の、本文の点（view の座標。先頭が見えている前提）。
  private func bandPoint(_ surface: MetalTextSurface, _ index: Int) -> CGPoint {
    CGPoint(
      x: surface.surfaceLayout.text.minX + 20,
      y: surface.config.topInset + CGFloat(surface.rows.top(ofBand: index) + 5))
  }

  /// 表示の構成が帯を持たなければ、畳んだ行は高さ 0 で帯は出ない。空の畳みは帯を持たない。
  func testBandsNeedTheBandPresentationAndANonEmptyFold() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let lineHeight = Double(surface.config.lineHeight)
    surface.setRows(folded([10..<12, 20..<30]))
    let text = surface.currentContent!.text
    surface.selectedRange = NSRange(
      location: text.lineStart(10) - 1, length: text.lineStart(12) - text.lineStart(10))
    surface.textView.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    surface.flush()
    XCTAssertEqual(surface.rows.fold(0), 10..<10, "前提: 面自身の編集で空になった畳み")
    XCTAssertEqual(surface.rows.y(ofLine: 28), 18 * lineHeight + 22, "空の畳みは帯を持たない")
    surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: folded([20..<30]))
    XCTAssertEqual(surface.rows.y(ofLine: 30), 20 * lineHeight)
    XCTAssertFalse(surface.rows.hasBands)
  }

  /// 帯を押して同じ帯の上で離せば、受け手へ畳みの添字を知らせる（選択は変えない）。別の所で離せば知らせない。
  func testPressingABandTellsTheTarget() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let target = FoldRecorder()
    surface.setRows(folded([10..<50, 60..<150], target: target))
    surface.flush()
    let selection = surface.selectedRange
    let band = bandPoint(surface, 1)
    try mouse(opened, .leftMouseDown, at: band)
    try mouse(opened, .leftMouseUp, at: band)
    XCTAssertEqual(target.pressed, [1])
    XCTAssertEqual(surface.selectedRange, selection, "選択は変えない")
    try mouse(opened, .leftMouseDown, at: band)
    try mouse(opened, .leftMouseUp, at: point(opened, row: 2, column: 0))
    XCTAssertEqual(target.pressed, [1], "帯の外で離せば知らせない")
  }

  /// 中身が今と同じ並びを別の受け手で置くと、並びは作り直さず、帯の押下は新しい受け手だけへ届く（同じファイルの diff を
  /// 開き直すたびに、そのファイルの文書の面の並びを作り直さない）。
  func testPlacingTheSameRowsWithAnotherTargetOnlyRetargets() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let (first, second) = (FoldRecorder(), FoldRecorder())
    surface.setRows(folded([10..<50, 60..<150], target: first))
    surface.flush()
    let version = surface.rows.version
    surface.setRows(folded([10..<50, 60..<150], target: second))
    surface.flush()
    XCTAssertEqual(surface.rows.version, version, "並びは作り直さない")
    let band = bandPoint(surface, 1)
    try mouse(opened, .leftMouseDown, at: band)
    try mouse(opened, .leftMouseUp, at: band)
    XCTAssertEqual(first.pressed, [])
    XCTAssertEqual(second.pressed, [1])
  }

  /// ポインタが乗った帯は、自分とスクロールを共にする相手の面の両方で強調し、ホバーの地で描く。並びを置き直してもポインタ
  /// の下に同じ帯が在れば保ち、帯が動けば消える。
  func testHoveringABandHighlightsItOnBothSurfaces() throws {
    let left = try open(rows(200, width: 10), size: size)
    let window = PointerWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.answersAsKey = true
    window.contentView = left.surface.view
    left.surface.viewStateDidChange(size: size, scale: 2, visible: false)
    addTeardownBlock { @MainActor in window.contentView = nil }
    left.surface.setPresentation(Self.banded(), rows: SurfaceRows())
    let right = try hostedRows()
    right.surface.shareScroll(with: left.surface)
    left.surface.setRows(folded([10..<50, 60..<150]))
    right.surface.setRows(folded([10..<50, 60..<150]))
    let band = bandPoint(left.surface, 0)
    var shot = try pixelShot(right)
    XCTAssertEqual(shot.rgb(band.x, band.y), [0, 0, 255], "地")

    window.pointer = left.surface.textView.convert(band, to: nil)
    left.surface.refreshPointer()
    XCTAssertEqual(left.surface.drawn.foldHover, 0)
    XCTAssertEqual(right.surface.drawn.foldHover, 0, "相手の面の同じ添字の帯")
    shot = try pixelShot(right)
    XCTAssertEqual(shot.rgb(band.x, band.y), [255, 0, 0], "ホバーの地")

    left.surface.setRows(folded([10..<50, 60..<120]))
    XCTAssertEqual(left.surface.drawn.foldHover, 0, "ポインタの下に同じ帯が在れば保つ")
    left.surface.setRows(folded([60..<150]))
    XCTAssertNil(left.surface.drawn.foldHover, "帯が動けば消える")
    XCTAssertNil(right.surface.drawn.foldHover)
  }

  /// 打鍵で畳みに接する行の段の数が変わっても、読み直した累計は、全部の畳みを読み直したものと同じ。並びを置き直して先頭
  /// と末尾の畳みを引き継いでも同じ。
  func testFoldHeightsSettledPartlyMatchAFullSettle() throws {
    let opened = try hostedRows(wraps: true, width: 10)
    let surface = opened.surface
    surface.setRows(folded([10..<20, 30..<40, 60..<150, 160..<170]))
    surface.flush()
    for line in [29, 40, 59] {
      caret(surface, atLine: line)
      surface.textView.insertText(
        String(repeating: "w", count: 400),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      surface.flush()
      assertSettled(surface.rows, "行 \(line) に打った後")
    }
    surface.setRows(folded([10..<20, 30..<39, 60..<150, 160..<170]))
    assertSettled(surface.rows, "置き直した後")
  }

  /// 畳みを置き直すとき、行の範囲が同じまま先頭と末尾に続く畳みは引き継ぎ、間の畳みだけを読む。
  func testReplacingFoldsReadsOnlyTheChangedMiddle() {
    var folds = RowLayout.Folds()
    folds.replace([0..<3, 5..<9, 12..<20], inherits: false) { $0 * 2 }
    var reads = 0
    folds.replace([0..<3, 6..<9, 12..<20], inherits: true) {
      reads += 1
      return $0 * 2
    }
    XCTAssertEqual(reads, 2, "間の畳み 1 つの始まりと終わり")
    var fresh = RowLayout.Folds()
    fresh.replace([0..<3, 6..<9, 12..<20], inherits: false) { $0 * 2 }
    XCTAssertEqual(folds.foldedBefore, fresh.foldedBefore)
    XCTAssertEqual(folds.bandsBefore, fresh.bandsBefore)
  }

  private func assertSettled(_ rows: RowLayout, _ message: String) {
    var full = rows.folds
    full.settle(IndexSet(integersIn: 0..<full.count)) { rows.unfoldedHeight(before: $0) }
    XCTAssertEqual(rows.folds.foldedBefore, full.foldedBefore, message)
    XCTAssertEqual(rows.folds.bandsBefore, full.bandsBefore, message)
  }

  private func caret(_ surface: MetalTextSurface, atLine line: Int) {
    surface.selectedRange = NSRange(
      location: surface.currentContent!.text.lineStart(line), length: 0)
  }
}
