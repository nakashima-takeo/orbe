import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 差し込んだ行の複数出どころ・番号表示有無・弱参照保持・添字ごとの折り返し引き継ぎ（G1）。
@MainActor
final class SurfaceMultiSourceTests: EngineTestCase {
  private let size = CGSize(width: 480, height: 300)
  private let red = NSColor(srgbRed: 0.5, green: 0, blue: 0, alpha: 1)
  private let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)

  private var inline: SurfacePresentation {
    SurfacePresentation(
      showsMinimap: false, numberColumns: 2, signWidth: 18, showsMarks: false,
      lineStyles: [LineStyle(background: .color(red), sign: "-", signColor: blue)])
  }

  private let isKeyword = { (rgb: [Int]) in rgb[2] > 180 && rgb[0] < 120 && rgb[1] > 120 }

  private func long(_ tag: String, words: Int = 50) -> String {
    (0..<words).map { "\(tag)\($0)" }.joined(separator: " ")
  }

  /// 2 つの出どころを同時に差し込むと、それぞれの本文・役割の色で描かれ、`rowSourceRolesDidChange` で全出どころの
  /// 役割が反映される。`showsNumber: false` の行には左列の番号を描かない。
  func testMultipleSourcesDrawTheirOwnTextRolesAndNumberVisibility() throws {
    let opened = try open(rows(10), size: size)
    let surface = opened.surface
    let head = InsertedText()
    _ = head.lines(["let headLine = 1"])
    _ = head.setRole(.keyword, line: 0)
    let middle = InsertedText()
    _ = middle.lines(["let midLine = 2"])
    let insertions = [
      RowInsertion(
        line: 2,
        content: .lines([
          InsertedLine(line: 0, source: 0, showsNumber: true, style: 0),
          InsertedLine(line: 0, source: 1, showsNumber: false, style: 0),
        ]))
    ]
    surface.setPresentation(
      inline, rows: SurfaceRows(insertions: insertions, sources: [head, middle]))
    let config = surface.config
    let layout = surface.surfaceLayout
    let split = layout.gutter.other ?? 0
    let textRange = (layout.text.minX + 1)...(layout.text.minX + 80)
    let middleY = { (row: Double) in config.topInset + CGFloat(row + 0.5) * config.lineHeight }
    func inked(
      _ shot: PixelShot, _ x: ClosedRange<CGFloat>, _ y: CGFloat, _ test: ([Int]) -> Bool
    ) -> Bool {
      stride(from: x.lowerBound, to: x.upperBound, by: 0.5).contains { test(shot.rgb($0, y)) }
    }
    let number = { (rgb: [Int]) in rgb[1] > 60 }

    let before = try pixelShot(opened)
    XCTAssertTrue(inked(before, textRange, middleY(2), isKeyword), "出どころ 0 の役割の色")
    XCTAssertFalse(inked(before, textRange, middleY(3), isKeyword), "前提: 出どころ 1 はまだ無色")
    XCTAssertTrue(inked(before, 0...split, middleY(2), number), "showsNumber: true は番号を描く")
    XCTAssertFalse(inked(before, 0...split, middleY(3), number), "showsNumber: false は番号を描かない")

    let changed = middle.setRole(.keyword, line: 0)
    surface.rowSourceRolesDidChange(changed)
    let after = try pixelShot(opened)
    XCTAssertTrue(inked(after, textRange, middleY(3), isKeyword), "出どころ 1 の役割更新が反映される")
  }

  /// `showsNumber: false` の差し込んだ行は、2 列の左列の最大桁幅を広げない。
  func testHiddenNumberLinesDoNotWidenTheOtherNumberColumn() throws {
    let opened = try open(rows(5), size: size)
    let surface = opened.surface
    let source = InsertedText()
    _ = source.lines((0..<1_000).map { "line \($0)" })
    var narrowColumn = inline
    narrowColumn.numberWidth = 16
    surface.setPresentation(narrowColumn, rows: SurfaceRows())
    let baseOther = try XCTUnwrap(surface.surfaceLayout.gutter.other)

    surface.setRows(
      SurfaceRows(
        insertions: [
          RowInsertion(line: 1, content: .lines([InsertedLine(line: 999, showsNumber: false)]))
        ], sources: [source]))
    XCTAssertEqual(
      surface.surfaceLayout.gutter.other, baseOther,
      "showsNumber: false の 4 桁行は左列の幅を広げない")

    surface.setRows(
      SurfaceRows(
        insertions: [
          RowInsertion(line: 1, content: .lines([InsertedLine(line: 999, showsNumber: true)]))
        ], sources: [source]))
    XCTAssertGreaterThan(
      try XCTUnwrap(surface.surfaceLayout.gutter.other), baseOther,
      "showsNumber: true の 4 桁行は左列の幅を広げる")
  }

  /// 面は出どころを弱参照で保持し、呼び手が手放せば解放される。解放済みの要素があっても `rowSourceRolesDidChange` や
  /// 幅変更による折り返し再計算は安全に動き、生きている出どころの役割が反映される。
  func testRowSourcesAreHeldWeaklyAndDeallocatedEntriesDoNotBreakRoleUpdates() throws {
    let opened = try open(rows(5), size: size)
    let surface = opened.surface
    weak var weakFirst: InsertedText?
    let second = InsertedText()
    _ = second.lines(["let second = 2"])
    do {
      let first = InsertedText()
      _ = first.lines(["let first = 1"])
      weakFirst = first
      surface.setPresentation(
        inline,
        rows: SurfaceRows(
          insertions: [
            RowInsertion(
              line: 1,
              content: .lines([
                InsertedLine(line: 0, source: 0),
                InsertedLine(line: 0, source: 1),
              ]))
          ], sources: [first, second]))
    }
    XCTAssertNil(weakFirst, "出どころ 0 は面から強参照されず解放される")
    surface.placeStateDidChange(size: CGSize(width: 260, height: size.height))
    let changed = second.setRole(.keyword, line: 0)
    surface.rowSourceRolesDidChange(changed)
    let config = surface.config
    let layout = surface.surfaceLayout
    let y = config.topInset + 2.5 * config.lineHeight
    let shot = try pixelShot(opened)
    XCTAssertTrue(
      stride(from: layout.text.minX + 1, to: layout.text.minX + 80, by: 0.5).contains {
        isKeyword(shot.rgb($0, y))
      }, "出どころ 0 解放後も、生きている出どころ 1 の役割が更新される")
  }

  /// 複数出どころの増減・差し替えで添字ごとの折り返しメモが引き継がれ、同じ行番号でも出どころ添字を取り違えない。
  func testMultipleSourcesDistinguishSameLineNumbersAndPreserveFirstSourceWraps() throws {
    let opened = try open("a\nb\nc\n", name: "a.txt", size: size)
    _ = host(opened, size: size)
    let surface = opened.surface
    let lineHeight = Double(surface.config.lineHeight)

    let old = InsertedText()
    _ = old.lines([long("oldA"), long("oldB")])
    let middle = InsertedText()
    _ = middle.lines(["short", long("midLong")])
    let middle2 = InsertedText()
    _ = middle2.lines([long("mid2Long"), "tiny"])

    surface.setPresentation(
      inline,
      rows: SurfaceRows(
        insertions: [
          RowInsertion(line: 0, content: .lines([InsertedLine(line: 0, source: 0)])),
          RowInsertion(line: 2, content: .lines([InsertedLine(line: 1, source: 0)])),
        ], sources: [old]))
    let oldWrap0 = try XCTUnwrap(surface.rows.wrap(ofInserted: 0, inBlock: 0))
    XCTAssertGreaterThanOrEqual(oldWrap0.segments, 2, "前提: 出どころ 0 の行 0 は折り返す")
    XCTAssertNotNil(surface.inserted[0].wraps?.wrap(ofLine: 1), "前提: 出どころ 0 の行 1 も覚えている")

    // [old] → [old, middle] で添字 0 のメモを保持したまま添字 1 を折り返す。
    surface.setRows(
      SurfaceRows(
        insertions: [
          RowInsertion(line: 0, content: .lines([InsertedLine(line: 0, source: 0)])),
          RowInsertion(line: 1, content: .lines([InsertedLine(line: 1, source: 1)])),
        ], sources: [old, middle]))
    XCTAssertNotNil(
      surface.inserted[0].wraps?.wrap(ofLine: 1),
      "[old] → [old, middle] でも添字 0 の SourceWraps が破棄されない")
    XCTAssertEqual(surface.rows.wrap(ofInserted: 0, inBlock: 0), oldWrap0)
    let midWrap1 = try XCTUnwrap(surface.rows.wrap(ofInserted: 0, inBlock: 1))
    XCTAssertGreaterThanOrEqual(midWrap1.segments, 2, "出どころ 1 の長い行も折り返す")

    // 同じ行番号 0 でも source 0（長行）から source 1（短行）へ替えると 1 段になる。
    surface.setRows(
      SurfaceRows(
        insertions: [
          RowInsertion(line: 0, content: .lines([InsertedLine(line: 0, source: 1)]))
        ], sources: [old, middle]))
    XCTAssertNil(surface.rows.wrap(ofInserted: 0, inBlock: 0), "source 1 の行 0 は短いので 1 段")
    XCTAssertEqual(surface.rows.y(ofLine: 0), lineHeight)

    // 添字 1 だけ別インスタンスへ差し替えても添字 0 のメモは引き継ぎ、添字 1 は新しい内容で折り返す。
    surface.setRows(
      SurfaceRows(
        insertions: [
          RowInsertion(line: 0, content: .lines([InsertedLine(line: 0, source: 1)]))
        ], sources: [old, middle2]))
    XCTAssertNotNil(
      surface.inserted[0].wraps?.wrap(ofLine: 1), "添字 1 の差し替えで添字 0 のメモは捨てない")
    XCTAssertGreaterThanOrEqual(
      try XCTUnwrap(surface.rows.wrap(ofInserted: 0, inBlock: 0)).segments, 2,
      "差し替えた添字 1 の長い行が折り返す")

    // [old, middle2] → [old] へ縮小しても添字 0 はそのまま維持される。
    surface.setRows(
      SurfaceRows(
        insertions: [
          RowInsertion(line: 0, content: .lines([InsertedLine(line: 0, source: 0)]))
        ], sources: [old]))
    XCTAssertEqual(surface.rows.wrap(ofInserted: 0, inBlock: 0), oldWrap0)
  }

  /// 折り返し上限の判定は、本文と全出どころの参照行 UTF-8 バイト数の合計で行う。
  func testWrapLimitSumsInsertedBytesAcrossAllSources() throws {
    let opened = try open("a\nb\nc\n", name: "a.txt", size: size)
    _ = host(opened, size: size)
    let surface = opened.surface
    let first = InsertedText()
    _ = first.lines([String(repeating: "a", count: Self.wrapLimit / 2)])
    let second = InsertedText()
    _ = second.lines([String(repeating: "b", count: Self.wrapLimit / 2 + 10)])

    surface.setPresentation(
      inline,
      rows: SurfaceRows(
        insertions: [
          RowInsertion(line: 0, content: .lines([InsertedLine(line: 0, source: 0)]))
        ], sources: [first, second]))
    XCTAssertNotNil(surface.rows.wrapping, "前提: 片方だけ参照すれば上限内")

    surface.setRows(
      SurfaceRows(
        insertions: [
          RowInsertion(line: 0, content: .lines([InsertedLine(line: 0, source: 0)])),
          RowInsertion(line: 1, content: .lines([InsertedLine(line: 0, source: 1)])),
        ], sources: [first, second]))
    XCTAssertNil(surface.rows.wrapping, "2 つ目の出どころを含めた合計が上限を超えれば折り返さない")
  }
}
