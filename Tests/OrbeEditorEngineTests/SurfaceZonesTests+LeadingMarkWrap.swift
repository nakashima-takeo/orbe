import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 折り返す面の行の頭の印——印を出せる行の線は、折り返した行（文書の行と差し込んだ行）の全部の段に通り、絵は行の 1 段目に
/// 出る。ポインタが行のどの段にあっても、その行。引いて作る範囲は行で数える。壊れると、折り返した行の続きの段で入口が
/// 消える・別の行の入口が出る・段の途中で離した範囲が 1 行ずれる。
extension SurfaceZonesTests {
  /// 行 2 の前に、組 0 の削除行 1 つ（折り返す）。行 0〜5 が組 0 で、行 2 は折り返す長い行の面。
  func wrappedMarked() throws -> Marked {
    let words = (0..<60).map { "w\($0)" }.joined(separator: " ")
    let body = ["a", "b", words, "c", "d", "e"].joined(separator: "\n")
    let opened = try open(body, name: "a.txt", size: size)
    _ = host(opened, size: size)
    let surface = opened.surface
    var presentation = Self.presentation
    presentation.wraps = true
    let source = InsertedText()
    var inserted = source.lines([words])
    inserted[0].markGroup = 0
    let target = MarkRecorder()
    surface.setPresentation(
      presentation,
      rows: SurfaceRows(
        insertions: [RowInsertion(line: 2, content: .lines(inserted))],
        spans: [LineSpan(line: 0, markGroup: 0)], source: source, leadingMarkTarget: target))
    return Marked(opened: opened, target: target, thread: ThreadZone(comment: ""))
  }

  /// 塊 0 の差し込んだ行 0 の段 `segment` の中ほどの点。
  func insertedSegmentPoint(_ surface: MetalTextSurface, segment: Int, x: CGFloat = 200) -> CGPoint
  {
    insertedPoint(surface, line: segment, x: x)
  }

  /// 文書の行 `row` の段 `segment` の中ほどの点。
  func segmentPoint(_ surface: MetalTextSurface, row: Int, segment: Int, x: CGFloat = 200)
    -> CGPoint
  {
    var point = rowPoint(surface, row: row, x: x)
    point.y += CGFloat(segment) * surface.config.lineHeight
    return point
  }

  /// ポインタが折り返した行のどの段にあっても、その行に絵が出て、絵は行の 1 段目に描かれる。線は行の全部の段に通る。
  func testTheMarkOfAWrappedRowFollowsTheRowNotTheSegment() throws {
    let setup = try wrappedMarked()
    let surface = setup.opened.surface
    let removed = try XCTUnwrap(surface.rows.wrap(ofInserted: 0, inBlock: 0), "前提: 削除行は折り返す")
    let body = try XCTUnwrap(surface.rows.wrap(ofLine: 2), "前提: 行 2 は折り返す")
    for segment in 0..<removed.segments {
      surface.hover(at: insertedSegmentPoint(surface, segment: segment))
      XCTAssertEqual(surface.drawn.leadingMark?.hover, .inserted(block: 0, line: 0), "段 \(segment)")
    }
    for segment in 0..<body.segments {
      surface.hover(at: segmentPoint(surface, row: 2, segment: segment))
      XCTAssertEqual(surface.drawn.leadingMark?.hover, .document(2), "段 \(segment)")
    }
    let last = segmentPoint(surface, row: 2, segment: body.segments - 1)
    let shot = try pixelShot(setup.opened)
    XCTAssertEqual(shot.rgb(12, rowPoint(surface, row: 2).y), [0, 255, 0], "絵は 1 段目")
    XCTAssertNotEqual(shot.rgb(12, last.y), [0, 255, 0], "続きの段に絵は無い")
    for segment in 0..<removed.segments {
      XCTAssertEqual(
        shot.rgb(1, insertedSegmentPoint(surface, segment: segment).y), [255, 0, 0],
        "削除行の段 \(segment) の線")
    }
    XCTAssertEqual(shot.rgb(1, last.y), [255, 0, 0], "文書の行の最後の段の線")
  }

  /// 引いて作る範囲は行で数える——折り返した行の途中の段で離しても、その行までが範囲。
  func testDraggingTheMarkOverAWrappedRowCountsRows() throws {
    let setup = try wrappedMarked()
    let (opened, target) = (setup.opened, setup.target)
    let surface = opened.surface
    let body = try XCTUnwrap(surface.rows.wrap(ofLine: 2))
    try mouse(opened, .leftMouseDown, at: rowPoint(surface, row: 0, x: 12))
    let middle = segmentPoint(surface, row: 2, segment: body.segments / 2)
    try mouse(opened, .leftMouseDragged, at: middle)
    try mouse(opened, .leftMouseUp, at: middle)
    XCTAssertEqual(target.lines.last?.0, .document(0))
    XCTAssertEqual(target.lines.last?.1, .document(2))
    try mouse(opened, .leftMouseDown, at: insertedSegmentPoint(surface, segment: 1, x: 12))
    try mouse(opened, .leftMouseUp, at: insertedSegmentPoint(surface, segment: 1, x: 12))
    XCTAssertEqual(target.lines.last?.0, .source(0), "削除行の続きの段の頭の列も、その削除行")
  }
}
