import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// `LineStyle` の下地色（`underlay`）と左端縦バー（`leadingBar`）（G2）。
@MainActor
final class SurfaceLineStyleExtrasTests: EngineTestCase {
  private let size = CGSize(width: 360, height: 300)
  private let redHalf = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.5)
  private let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
  private let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
  private let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

  /// 下地色は行の地と斜線模様の下に敷かれ、左端縦バーはガター幅を変えずに左端に描かれる。
  func testUnderlayDrawsBeneathBackgroundAndHatchWithoutShiftingGutter() throws {
    let opened = try open("line0\nline1\nline2\n", name: "a.txt", size: size)
    let surface = opened.surface
    let plain = SurfacePresentation(
      showsMinimap: false, showsMarks: false,
      lineStyles: [LineStyle(background: .color(redHalf))])
    surface.setPresentation(plain, rows: SurfaceRows())
    let plainColumn = surface.surfaceLayout.column
    let plainTextX = surface.surfaceLayout.text.minX

    let presentation = SurfacePresentation(
      showsMinimap: false, showsMarks: false,
      lineStyles: [
        LineStyle(
          background: .color(redHalf), underlay: blue,
          leadingBar: LeadingBar(width: 3, color: green)),
        LineStyle(
          background: .hatch(color: white, width: 1, spacing: 6), underlay: blue,
          leadingBar: LeadingBar(width: 3, color: green)),
      ])
    surface.setPresentation(
      presentation,
      rows: SurfaceRows(
        insertions: [RowInsertion(line: 1, content: .lines([InsertedLine(style: 1)]))],
        spans: [LineSpan(line: 0, style: 0), LineSpan(line: 1)]))
    XCTAssertEqual(surface.surfaceLayout.column, plainColumn, "leadingBar はガター幅を増やさない")
    XCTAssertEqual(surface.surfaceLayout.text.minX, plainTextX, "本文の開始 X は変わらない")

    let shot = try pixelShot(opened)
    let config = surface.config
    let y0 = config.topInset + 0.5 * config.lineHeight
    let y1 = config.topInset + 1.5 * config.lineHeight

    XCTAssertEqual(shot.rgb(1, y0), [0, 255, 0], "文書行の左端に leadingBar")
    let blended = shot.rgb(10, y0)
    XCTAssertGreaterThan(blended[0], 115, "半透明の赤の地が載る")
    XCTAssertLessThan(blended[1], 10)
    XCTAssertGreaterThan(blended[2], 115, "下の青い下地色が透けて合成される")

    XCTAssertEqual(shot.rgb(1, y1), [0, 255, 0], "差し込んだ行の左端に leadingBar")
    let samples = stride(from: CGFloat(100), to: CGFloat(160), by: 0.5).map { shot.rgb($0, y1) }
    XCTAssertTrue(
      samples.contains { $0[0] > 240 && $0[1] > 240 && $0[2] > 240 }, "斜線の画素が在る")
    XCTAssertTrue(
      samples.contains { $0[0] < 10 && $0[1] < 10 && $0[2] > 240 }, "斜線の隙間から下地色の青が見える")
  }

  /// 折り返した行の全段と、並列の相手揃えで生じた字の無い段（`blankSegments`）にも、下地色と左端縦バーが通る。
  func testUnderlayAndLeadingBarSpanWrappedSegmentsAndPairedBlankSegments() throws {
    let longLine = (0..<45).map { "word\($0)" }.joined(separator: " ")
    let left = try open("short\nend\n", name: "a.txt", size: size)
    let right = try open("\(longLine)\nend\n", name: "a.txt", size: size)
    let source = InsertedText()
    _ = source.lines(["shortIns", longLine])

    let presentation = SurfacePresentation(
      showsMinimap: false, showsMarks: false,
      lineStyles: [
        LineStyle(underlay: blue, leadingBar: LeadingBar(width: 3, color: green)),
        LineStyle(background: .hatch(color: white, width: 1, spacing: 6)),
      ],
      gapStyle: 1)
    left.surface.setPresentation(
      presentation,
      rows: SurfaceRows(
        insertions: [RowInsertion(line: 1, content: .lines([InsertedLine(line: 0, style: 0)]))],
        spans: [LineSpan(line: 0, style: 0), LineSpan(line: 1)], sources: [source]))
    right.surface.setPresentation(
      presentation,
      rows: SurfaceRows(
        insertions: [RowInsertion(line: 1, content: .lines([InsertedLine(line: 1, style: 0)]))],
        spans: [LineSpan(line: 0, style: 0), LineSpan(line: 1)], sources: [source]))

    let stack = stackPair(left.surface, right.surface, size: size)
    let lineHeight = left.surface.config.lineHeight
    XCTAssertGreaterThanOrEqual(
      left.surface.rows.blankSegments(ofLine: 0), 1, "前提: 左の文書行 0 に字の無い段が生じる")
    XCTAssertGreaterThanOrEqual(
      left.surface.rows.height(ofInserted: 0, inBlock: 0), 2, "前提: 左の差し込んだ行にも字の無い段が生じる")

    let shot = try stack.pixelShot()
    let docBlankY = CGFloat(left.surface.rows.y(ofSegment: 1, line: 0)) + lineHeight / 2
    let insBlankY =
      CGFloat(left.surface.rows.top(ofBlock: 0)) + 1.5 * lineHeight

    for (label, y) in [("文書行の字の無い段", docBlankY), ("差し込んだ行の字の無い段", insBlankY)] {
      XCTAssertEqual(shot.rgb(1, y), [0, 255, 0], "\(label) にも左端縦バーが通る")
      let samples = stride(from: CGFloat(100), to: CGFloat(160), by: 0.5).map { shot.rgb($0, y) }
      XCTAssertTrue(
        samples.contains { $0[0] > 240 && $0[1] > 240 && $0[2] > 240 }, "\(label) に斜線")
      XCTAssertTrue(
        samples.contains { $0[0] < 10 && $0[1] < 10 && $0[2] > 240 }, "\(label) に下地色の青")
    }

    // 右面の折り返し続きの段にも下地色と左端縦バーが出る。
    let rightX = size.width + 1
    XCTAssertEqual(shot.rgb(rightX + 1, docBlankY), [0, 255, 0], "右の折り返し続きの段に左端縦バー")
    XCTAssertEqual(shot.rgb(rightX + 10, docBlankY), [0, 0, 255], "右の折り返し続きの段に下地色")
  }
}
