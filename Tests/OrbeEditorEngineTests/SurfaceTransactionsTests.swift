import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 面の取引をまとめて確定する——載せる側がまとめた操作の中の面は、操作の終わりに 1 回だけ確定し、相手どうしの 2 面
/// （並びの左右の面の区画）は取引を共にし、相手が閉じた面は相手と同じ高さの空きを 0 にする。壊れると、差分を開くたびに
/// 全部の行を何度も折り返して待たされる、並列の差分で片側だけが先に確定して左右の行がずれたコマが出る、インラインに
/// 替えた後も相手の絵の高さの空きが残る。
@MainActor
final class SurfaceTransactionsTests: EngineTestCase {
  private let size = CGSize(width: 400, height: 300)

  private func pair() throws -> (Opened, Opened) {
    let a = try open(rows(200), size: size)
    let b = try open(rows(120), size: size)
    for opened in [a, b] {
      opened.surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: SurfaceRows())
    }
    stackPair(a.surface, b.surface, size: size)
    return (a, b)
  }

  /// まとめた操作の中では確定せず、終わりに 1 回だけ確定する。確定の後の仕事は、確定した値を読む。
  func testOperationsInOneBatchSettleOnceAtTheEnd() throws {
    let opened = try open(rows(200), size: size)
    let surface = opened.surface
    let before = surface.viewport
    var seen: [CGFloat] = []
    transactMetalTextSurfaces {
      surface.placeStateDidChange(size: CGSize(width: 400, height: 150), scale: 2, visible: false)
      XCTAssertEqual(surface.viewport, before, "まとめた操作の中では、見えている範囲は確定の前の値")
      transactMetalTextSurfaces {
        surface.placeStateDidChange(size: CGSize(width: 400, height: 600), scale: 2, visible: false)
      } then: {
        seen.append(surface.viewport.visibleLines)
      }
      XCTAssertEqual(seen, [], "入れ子の確定の後の仕事は、一番外側の確定の後")
    } then: {
      seen.append(surface.viewport.visibleLines)
    }
    XCTAssertEqual(seen.count, 2)
    XCTAssertEqual(seen.first, seen.last)
    XCTAssertGreaterThan(try XCTUnwrap(seen.first), before.visibleLines, "最後に置いた大きさで確定する")
  }

  /// まとめた操作の中で幅を 2 回変えても、全部の行の折り返しは 1 回——縦の並びの版は、別々に確定したときより少なく進む。
  func testABatchWrapsAllLinesOnce() throws {
    let text = rows(50, width: 200)
    let separateOpened = try open(text, size: size)
    let batchedOpened = try open(text, size: size)
    let (separate, batched) = (separateOpened.surface, batchedOpened.surface)
    let widths: [CGFloat] = [360, 300]
    var version = separate.rows.version
    for width in widths {
      separate.placeStateDidChange(
        size: CGSize(width: width, height: 300), scale: 2, visible: false)
    }
    let apart = separate.rows.version - version
    version = batched.rows.version
    transactMetalTextSurfaces {
      for width in widths {
        batched.placeStateDidChange(
          size: CGSize(width: width, height: 300), scale: 2, visible: false)
      }
    }
    XCTAssertEqual(apart, 2, "前提: 別々に確定すると、幅ごとに折り返す")
    XCTAssertEqual(batched.rows.version - version, 1)
    XCTAssertEqual(batched.rows.wrapping?.width, separate.rows.wrapping?.width)
  }

  /// まとめた操作の中で作った面も、操作の終わりに、置いた並びを描く材料へ出す。
  func testASurfaceMadeInsideABatchDrawsTheRowsPlacedInIt() throws {
    var made: Result<Opened, Error>?
    transactMetalTextSurfaces {
      made = Result { try open(rows(20), size: size) }
      (try? made?.get())?.surface.setPresentation(
        SurfacePresentation(showsMinimap: false),
        rows: SurfaceRows(insertions: [RowInsertion(line: 3, content: .lines([InsertedLine()]))]))
    }
    let surface = try XCTUnwrap(made).get().surface
    XCTAssertEqual(surface.drawn.rows.boundaries, [3])
    XCTAssertEqual(surface.drawn.rows.lineHeight, surface.rows.lineHeight)
  }

  /// 片方の面の取引の中で、もう片方の面に行った操作は、その取引の終わりに一緒に確定する。
  func testASurfaceTouchedInsideItsPartnersTransactionSettlesWithIt() throws {
    let (a, b) = try pair()
    a.surface.flush()
    let box = BoxZone(height: 45)
    a.surface.transact {
      b.surface.setRows(SurfaceRows(insertions: [RowInsertion(line: 0, content: .zone(box))]))
      XCTAssertTrue(b.surface.pending.isEmpty, "相手の取引が進んでいる間は確定しない")
    }
    XCTAssertFalse(b.surface.pending.isEmpty)
    XCTAssertEqual(b.surface.drawn.rows.heights, [45])
  }

  /// 相手を持たない面は、ほかの面の取引の中でも、その場で確定する。
  func testAnUnrelatedSurfaceSettlesOnItsOwn() throws {
    let a = try open(rows(20), size: size)
    let b = try open(rows(20), size: size)
    b.surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: SurfaceRows())
    b.surface.flush()
    let box = BoxZone(height: 45)
    a.surface.transact {
      b.surface.setRows(SurfaceRows(insertions: [RowInsertion(line: 0, content: .zone(box))]))
      XCTAssertFalse(b.surface.pending.isEmpty)
    }
  }

  /// 片方の面を閉じると、相手の関係が外れる——残った面は、相手と同じ高さの空きの高さが 0 になる。
  func testClosingASurfaceLeavesItsPartnerOnItsOwn() throws {
    let (a, b) = try pair()
    let box = BoxZone(height: 45)
    a.surface.setRows(SurfaceRows(insertions: [RowInsertion(line: 10, content: .zone(box))]))
    b.surface.setRows(SurfaceRows(insertions: [RowInsertion(line: 10, content: .gap(box))]))
    XCTAssertEqual(b.surface.drawn.rows.heights, [45], "前提: 空きは相手の絵の高さ")
    a.surface.close()
    XCTAssertNil(a.surface.partner)
    XCTAssertNil(b.surface.partner)
    XCTAssertEqual(b.surface.drawn.rows.heights, [0])
  }
}
