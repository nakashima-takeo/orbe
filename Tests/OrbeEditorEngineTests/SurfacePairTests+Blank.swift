import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 項目の高さのうち段の数を超える分（字の無い段）——面が作る空きの地で塗られ、行の型の地は字の段にだけ出て、押せば
/// その行の最後の段に当たり、Page Down はその下の行へ進み、先頭に見えているときに折り返しが変わっても、相手の面の字を
/// 手がかりに同じ所が残る。壊れると、短い行の下の空きが追加・削除の色で塗られて行が長く見える・空きを押すとキャレットが
/// 別の行へ飛ぶ・相手の行が 1 ページより高い所で、Page Down を押しても先へ進まない・幅を変えると、長い行の途中を読んで
/// いた並列の差分が、行の頭へ戻る。
extension SurfacePairTests {
  /// 字の無い段と、詰め物の高さの全部と、相手と同じ高さの空きは、空きの地（斜線）。行の型の地は字の段だけ。
  func testBlankSegmentsPadsAndGapsDrawTheGapFill() throws {
    let both = try pair(text([10, 10, 10]), text([10, 160, 10, 160]))
    let (left, right) = (both.left.surface, both.right.surface)
    let zone = BoxZone(height: 40, color: .clear)
    left.setRows(
      SurfaceRows(
        insertions: [
          RowInsertion(line: 1, content: .lines([InsertedLine(style: 0)])),
          RowInsertion(line: 3, content: .gap(zone)),
        ], spans: [LineSpan(line: 2, style: 1)]))
    right.setRows(SurfaceRows(insertions: [RowInsertion(line: 4, content: .zone(zone))]))
    assertPaired(both)
    let rows = left.rows
    XCTAssertGreaterThan(rows.height(ofInserted: 0, inBlock: 0), 2, "前提: 詰め物が、相手の折り返した行の高さ")
    XCTAssertGreaterThan(rows.height(ofLine: 2), 2, "前提: 型のある短い行の下に、字の無い段")
    let shot = try pixelShot(both.left)
    let config = left.config
    let xs = 500..<600
    /// 縦の位置 `unit`（表示の単位）の段の、右寄りの画素のうち、赤い地・それ以外の色の画素の数。
    let count = { (unit: Double) -> (red: Int, other: Int) in
      let y = (config.topInset + CGFloat(unit + 0.5) * config.lineHeight) * 2
      var (red, other) = (0, 0)
      for x in xs {
        let rgb = shot.rgb(CGFloat(x) / 2, y / 2)
        if rgb[0] > 100, rgb[1] < 12 {
          red += 1
        } else if rgb.contains(where: { $0 >= 12 }) {
          other += 1
        }
      }
      return (red, other)
    }
    let hatched = { (unit: Double) -> Bool in
      let found = count(unit)
      return found.red == 0 && found.other > 0 && found.other < xs.count / 2
    }
    let pad = rows.unit(ofBlock: 0)
    XCTAssertTrue(hatched(pad), "詰め物の 1 段目")
    XCTAssertTrue(hatched(pad + 1), "詰め物の、相手の行に揃えた高さ")
    let styled = rows.unit(ofLine: 2)
    XCTAssertEqual(count(styled).red, xs.count, "行の型の地は字の段")
    XCTAssertTrue(hatched(styled + 1), "字の無い段は、行の型の地ではなく空きの地")
    XCTAssertTrue(hatched(rows.unit(ofBlock: 1) + 0.5), "相手と同じ高さの空き")
    XCTAssertEqual(count(rows.unit(ofLine: 0)).other, 0, "前提: 型の無い 1 段の行は塗らない")
  }

  /// 字の無い段を押すと、その行の最後の段の、押した横の位置の字（字より右なら行末）に当たる。字の無い段の上には、
  /// 点の下の字が無い。
  func testPressingABlankSegmentHitsTheLinesLastSegment() throws {
    let both = try pair(text([10, 10]), text([160, 10]))
    let left = both.left.surface
    XCTAssertGreaterThan(left.rows.height(ofLine: 0), 2, "前提: 字の無い段が在る")
    let config = left.config
    let column = left.surfaceLayout.column
    let blank = config.topInset + config.lineHeight * 1.5
    XCTAssertEqual(left.hit(CGPoint(x: column + 300, y: blank))?.offset, 10, "字より右は行末")
    XCTAssertEqual(left.hit(CGPoint(x: column + 300, y: blank))?.row, 0)
    XCTAssertEqual(
      left.hit(CGPoint(x: column + config.cell * 3.1, y: blank))?.offset, 3, "押した横の位置の字")
    XCTAssertNil(left.character(at: CGPoint(x: column + config.cell * 3.1, y: blank)))
    XCTAssertNotNil(
      left.character(at: CGPoint(x: column + config.cell * 3.1, y: config.topInset + 2)),
      "前提: 字の段の上には、点の下の字が在る")
  }

  /// 相手の面の対の行が 1 ページより高い行から、Page Down は、字の無い段の下に在る次の行へ進む。
  func testPageDownMovesPastTheBlankSegmentsOfALineTallerThanAPage() throws {
    let both = try pair(text([10, 3000, 10, 10]), text([10, 10, 10, 10]))
    let right = both.right.surface
    let text = both.right.document.text
    XCTAssertGreaterThan(
      right.rows.height(ofLine: 1), Int(right.viewportLines.visible) + 2,
      "前提: 行 1 は、字の無い段で 1 ページより高い")
    right.selectedRange = NSRange(location: text.lineStart(1) + 2, length: 0)
    right.placed.view.pageDown(nil)
    XCTAssertEqual(text.row(containing: right.selectedRange.location), 2)
  }

  /// 先頭に見えている段が、自分の面では字の無い段（字は相手の面の長い行の途中）のとき、幅を変えて折り返しが変わっても、
  /// 2 面とも、相手の面で読んでいた字の段が先頭に残る。
  func testABlankSegmentAtTheTopFollowsThePartnersText() throws {
    let lines = [10, 10, 10, 10, 10, 600] + [Int](repeating: 10, count: 40)
    var short = lines
    short[5] = 10
    let both = try pair(text(lines), text(short))
    let (left, right) = (both.left.surface, both.right.surface)
    let wrap = try XCTUnwrap(left.rows.wrap(ofLine: 5))
    XCTAssertGreaterThan(wrap.segments, 8, "前提: 左の行は何段にも折り返す")
    right.scroll(to: RowPosition(line: 5, offset: 6))
    right.flush()
    XCTAssertEqual(left.viewport.top, RowPosition(line: 5, offset: 6), "前提: 左の面は長い行の途中")
    XCTAssertEqual(right.viewport.top, RowPosition(line: 5, offset: 6), "前提: 右の面は字の無い段")
    let head = wrap.start(of: 6)
    transactMetalTextSurfaces {
      for surface in [left, right] {
        surface.viewStateDidChange(size: CGSize(width: 300, height: 300), scale: 2, visible: false)
      }
    }
    right.flush()
    let segment = try XCTUnwrap(left.rows.wrap(ofLine: 5)).segment(containing: head)
    XCTAssertGreaterThan(segment, 6, "前提: 狭くなって、読んでいた字の段が下がった")
    XCTAssertEqual(left.viewport.top, RowPosition(line: 5, offset: segment))
    XCTAssertEqual(right.viewport.top, RowPosition(line: 5, offset: segment))
  }
}
