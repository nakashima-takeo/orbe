import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 斜線の模様の行の型——線の画素と塗らない画素が並び、線は右上がりに上下の行へつながり、スクロールすると本文と一緒に動く。
/// 壊れると、並列の diff の詰め物が何も無い行に見える・行の境で線が食い違う・スクロールしても模様だけが止まって見える。
extension SurfaceDiffGearTests {
  func testHatchedLinesDrawDiagonalLinesThatScrollWithTheText() throws {
    let opened = try open(rows(40), size: CGSize(width: 600, height: 300))
    let surface = opened.surface
    let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    surface.setPresentation(
      SurfacePresentation(
        showsMinimap: false, showsMarks: false,
        lineStyles: [LineStyle(background: .hatch(color: white, width: 1, spacing: 6))]),
      rows: SurfaceRows(insertions: [
        RowInsertion(line: 2, content: .lines([InsertedLine(style: 0), InsertedLine(style: 0)]))
      ]))
    let config = surface.config
    let lineHeight = Int(config.lineHeight * 2)
    let top = Int((config.topInset + 2 * config.lineHeight) * 2)
    let ys = top..<(top + 2 * lineHeight)
    let xs = 800..<900
    let lit = { (shot: PixelShot, x: Int, y: Int) in shot.hasInk(CGFloat(x) / 2, CGFloat(y) / 2) }
    let shot = try pixelShot(opened)
    let inked = ys.reduce(0) { count, y in count + xs.filter { lit(shot, $0, y) }.count }
    XCTAssertGreaterThan(inked, 0, "線の画素が在る")
    XCTAssertLessThan(inked, ys.count * xs.count / 2, "線の間は塗らない")
    XCTAssertFalse(xs.contains { lit(shot, $0, top - 2) }, "詰め物の外は塗らない")
    let broken = ys.dropLast().reduce(0) { count, y in
      count + xs.dropFirst().filter { lit(shot, $0, y) != lit(shot, $0 - 1, y + 1) }.count
    }
    XCTAssertEqual(broken, 0, "線は右上がりで、行の境をまたいでつながる")
    surface.scroll(toFirstLine: 1)
    let scrolled = try pixelShot(opened)
    let stayed = ys.reduce(0) { count, y in
      count + xs.filter { lit(shot, $0, y) != lit(scrolled, $0, y - lineHeight) }.count
    }
    XCTAssertEqual(stayed, 0, "模様は本文と一緒に動く")
  }
}
