import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

extension SurfaceInsertedCharactersTests {
  private struct Drawn: Equatable {
    let rect: SIMD4<Float>
    var uv = SIMD2<Float>()
    let color: UInt32
  }

  private struct Drawing: Equatable {
    var glyphs: [Drawn] = []
    var grounds: [Drawn] = []
    var strikes: [Drawn] = []
    var decorations: [Drawn] = []
    var selections: [Drawn] = []
    var highlights: [Drawn] = []
  }

  private func drawing(_ opened: Opened) throws -> Drawing {
    _ = try pixelShot(opened)
    let id = opened.surface.id
    return RenderThread.shared.performAndWait { renderer in
      guard let frame = renderer.slot(id)?.builder else { return Drawing() }
      let shapes = { (shapes: [ShapeInstance]) in
        shapes.map { Drawn(rect: $0.rect, color: $0.color) }
      }
      let sorted = { (shapes: [Drawn]) in
        shapes.sorted { ($0.rect.y, $0.rect.x) < ($1.rect.y, $1.rect.x) }
      }
      return Drawing(
        glyphs: frame.text.joined().map {
          Drawn(rect: SIMD4(lowHalf: $0.position, highHalf: $0.size), uv: $0.uv, color: $0.color)
        }.sorted { ($0.rect.y, $0.rect.x) < ($1.rect.y, $1.rect.x) },
        grounds: sorted(shapes(frame.characterShapes.under)),
        strikes: sorted(shapes(frame.characterShapes.over)),
        decorations: shapes(frame.decorShapes), selections: shapes(frame.overlays.under),
        highlights: shapes(frame.highlightShapes))
    }
  }

  private var colored: SurfacePresentation {
    var presentation = inline
    presentation.characterStyles = [
      CharacterStyle(
        background: .red, roleColors: [.string: .yellow, .keyword: .cyan], strikethrough: .orange),
      CharacterStyle(background: .blue, roleColors: [.keyword: .green]),
      CharacterStyle(background: .brown),
    ]
    return presentation
  }

  private final class RowSource: SurfaceRowSource {
    let rowSourceContent: SurfaceContent
    init(_ content: SurfaceContent) { rowSourceContent = content }
  }

  private struct Unit {
    var unit: UInt16
    var role: SyntaxRole?
    var style: Int?
    var piece = 0
    var isDotted = false
  }

  private func content(
    _ lines: [[Unit]]
  ) -> (content: SurfaceContent, characters: SurfaceCharacters.Rows) {
    let text = TextRope(
      lines.map { String(decoding: $0.map(\.unit), as: UTF16.self) }.joined(separator: "\n"))
    var roles = RoleRuns(length: text.length)
    var characters = SurfaceCharacters.Rows()
    for (row, units) in lines.enumerated() {
      let start = text.lineStart(row)
      var spans: [SurfaceCharacters.Span] = []
      for (column, unit) in units.enumerated() {
        let range = NSRange(location: start + column, length: 1)
        if let role = unit.role {
          roles.replace(range, with: [HighlightSpan(range: range, role: role)])
        }
        guard let style = unit.style else { continue }
        if column > 0, units[column - 1].piece == unit.piece, let last = spans.last {
          spans[spans.count - 1].columns = last.columns.lowerBound..<column + 1
        } else {
          spans.append(SurfaceCharacters.Span(columns: column..<column + 1, style: style))
        }
      }
      if !spans.isEmpty { characters.append(SurfaceCharacters.Row(line: row), spans) }
    }
    return (SurfaceContent(text: text, roles: roles, version: 0), characters)
  }

  private func units(hasRoles: Bool, _ generator: inout SplitMix) -> [Unit] {
    let pieces = Self.leftToRight.filter { $0 != "👍🏽" } + ["\u{202E}"]
    var units = line(&generator, of: pieces).utf16.map { Unit(unit: $0) }
    for run in WhitespaceRuns.runs(in: units.map(\.unit)) {
      for index in run { units[index].isDotted = true }
    }
    var column = 0
    while hasRoles, column < units.count {
      let end = min(units.count, column + Int.random(in: 1..<9, using: &generator))
      let role = [SyntaxRole?.none, .string, .keyword, .comment].randomElement(using: &generator)!
      for index in column..<end { units[index].role = role }
      column = end
    }
    column = Int.random(in: 0..<9, using: &generator)
    var piece = 0
    while column < units.count {
      let end = min(units.count, column + Int.random(in: 1..<12, using: &generator))
      let style = Int.random(in: 0..<3, using: &generator)
      piece += 1
      for index in column..<end { (units[index].style, units[index].piece) = (style, piece) }
      column = end + Int.random(in: 0..<9, using: &generator)
    }
    return units
  }

  private func merged(
    _ lines: [[Unit]], _ rows: InsertedCharacters.Rows?, _ sources: [[[Unit]]]
  ) -> [[Unit]] {
    var lines = lines
    for entry in rows?.entries ?? [] {
      let origin = sources[entry.row.source][entry.row.sourceLine]
      for (index, span) in (rows?.spans[entry.spans] ?? []).enumerated().reversed() {
        let units = origin[span.text].map { unit in
          Unit(
            unit: unit.unit, role: unit.role, style: span.style, piece: 1000 + index,
            isDotted: unit.isDotted)
        }
        let column = span.columns.lowerBound
        for later in lines[entry.row.line].indices[column...] where !units.isEmpty {
          lines[entry.row.line][later].piece += 10_000
        }
        lines[entry.row.line].insert(contentsOf: units, at: column)
      }
    }
    return lines
  }

  private func opened(
    _ body: [[Unit]], _ sources: [[[Unit]]], wraps: Bool,
    _ inserted: InsertedCharacters = InsertedCharacters()
  ) throws -> Opened {
    let text = body.map { String(decoding: $0.map(\.unit), as: UTF16.self) }
    let opened = try open(
      text.joined(separator: "\n"), name: "a.txt", size: size, wraps: wraps)
    place(sources, of: body, inserted, on: opened)
    return opened
  }

  private func place(
    _ sources: [[[Unit]]], of body: [[Unit]], _ inserted: InsertedCharacters, on opened: Opened
  ) {
    let origins = sources.map { content($0) }
    let insertions = [1, 3].map { boundary in
      RowInsertion(
        line: boundary,
        content: .lines((0..<2).map { InsertedLine(line: $0 + 1, source: boundary / 2) }))
    }
    opened.surface.setPresentation(
      colored,
      rows: SurfaceRows(
        insertions: insertions, sources: origins.map { RowSource($0.content) },
        characters: SurfaceCharacters(
          document: content(body).characters, sources: origins.map(\.characters)),
        insertedCharacters: inserted))
  }

  private func visible(_ dots: [SIMD2<Double>], on opened: Opened) -> [SIMD2<Double>] {
    let surface = opened.surface
    let area = surface.surfaceLayout.text
    return dots.filter { dot in
      guard case .line = surface.rows.item(atY: dot.y - Double(surface.topInset)) else {
        return false
      }
      return dot.x > Double(area.minX) && dot.x < Double(area.maxX) && dot.y < Double(size.height)
    }.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
  }

  private func dots(of lines: [[Unit]], on reference: Opened) throws -> [SIMD2<Double>] {
    let surface = reference.surface
    let env = try XCTUnwrap(surface.bodySite.editingEnvironment())
    return lines.enumerated().flatMap { row, units in
      units.indices.filter { units[$0].isDotted }.map { column in
        let head = env.geometry.place(ofColumn: column, row: row, upstream: false)
        let tail = env.geometry.place(ofColumn: column + 1, row: row, upstream: true)
        let top = env.rows.y(ofSegment: head.segment, line: row)
        return SIMD2(
          Double(surface.surfaceLayout.column + (head.x + tail.x) / 2),
          Double(surface.topInset) + top + env.rows.lineHeight / 2)
      }
    }
  }

  private func assertSame(_ actual: [Drawn], _ expected: [Drawn], _ label: String) {
    XCTAssertEqual(actual.count, expected.count, label)
    guard let index = zip(actual, expected).enumerated().first(where: { $1.0 != $1.1 })?.offset
    else { return }
    XCTFail("\(label) \(index) 番目: \(actual[index]) は \(expected[index]) と違う")
  }

  func testInsertedCharactersAreDrawnLikeTheLinesOwnCharacters() throws {
    var generator = SplitMix(seed: 0x9d)
    var (groundCount, dotCount, wrapCount) = (0, 0, 0)
    for wraps in [true, false] {
      let body = (0..<5).map { _ in units(hasRoles: false, &generator) }
      var sources = [false, true].map { hasRoles in
        (0..<4).map { _ in units(hasRoles: hasRoles, &generator) }
      }
      let opened = try opened(body, sources, wraps: wraps)
      for round in 0..<24 {
        let label = "折り返し \(wraps) 回 \(round)"
        let isRenewed = round % 4 == 3
        if isRenewed {
          let index = Int.random(in: 0..<2, using: &generator)
          sources[index] = (0..<4).map { _ in units(hasRoles: index == 1, &generator) }
        }
        let texts = sources.map { content($0).content.text }
        let next = InsertedCharacters(
          document: rows(opened.document.text, [texts[0]], styles: 3, &generator),
          sources: texts.map { rows($0, texts, styles: 3, &generator) })
        if isRenewed {
          place(sources, of: body, next, on: opened)
        } else {
          opened.surface.setInsertedCharacters(next)
        }

        let fitted = opened.surface.rows.insertedCharacters.characters
        let origins = sources.enumerated().map { index, lines in
          merged(
            lines, fitted.sources.indices.contains(index) ? fitted.sources[index] : nil, sources)
        }
        let lines = merged(body, fitted.document, sources)
        let reference = try self.opened(lines, origins, wraps: wraps)
        let (actual, expected) = (try drawing(opened), try drawing(reference))
        assertSame(actual.glyphs, expected.glyphs, "\(label): 字")
        assertSame(actual.grounds, expected.grounds, "\(label): 地")
        assertSame(actual.strikes, expected.strikes, "\(label): 取り消し線")
        let drawn = visible(
          actual.decorations.map {
            SIMD2(Double($0.rect.x + $0.rect.z / 2), Double($0.rect.y + $0.rect.w / 2)) / 2
          }, on: opened)
        let dots = visible(try dots(of: lines, on: reference), on: reference)
        XCTAssertEqual(drawn.count, dots.count, "\(label): 空白の点")
        for (drawn, dot) in zip(drawn, dots) {
          XCTAssertEqual(drawn.x, dot.x, accuracy: 0.5, "\(label): 空白の点")
          XCTAssertEqual(drawn.y, dot.y, accuracy: 0.5, "\(label): 空白の点")
        }
        groundCount += actual.grounds.count
        dotCount += drawn.count
        wrapCount += (0..<5).filter { opened.surface.rows.segments(ofLine: $0) > 1 }.count
      }
    }
    XCTAssertGreaterThan(groundCount, 100, "前提: 地がある")
    XCTAssertGreaterThan(dotCount, 100, "前提: 空白の点がある")
    XCTAssertGreaterThan(wrapCount, 20, "前提: 折り返す行がある")
  }

  func testDotsFollowTheLineEachSpaceComesFrom() throws {
    struct Case {
      let body: String
      let removed: String
      let text: Range<Int>
      let column: Int
      let dots: [Int]
    }
    let limit = LineShaper.headLimit
    let long = String(repeating: "y", count: limit)
    for sample in [
      Case(
        body: "return the  value", removed: "return the old value", text: 11..<14, column: 11,
        dots: [10, 14]),
      Case(
        body: "let a = b ", removed: "let a = b // comment", text: 10..<20, column: 10, dots: [9]),
      Case(body: "a b", removed: "a x b", text: 1..<3, column: 1, dots: []),
      Case(body: "ab", removed: "a  b", text: 1..<3, column: 1, dots: [1, 2]),
      Case(body: "ab", removed: "  ab ", text: 0..<2, column: 0, dots: [0, 1]),
      Case(body: "ab", removed: "ab \r", text: 2..<3, column: 2, dots: [2]),
      Case(body: " x", removed: long, text: 0..<limit, column: 1, dots: [0]),
      Case(body: "x y", removed: long, text: 0..<limit, column: 2, dots: []),
    ] {
      let columns = sample.column..<sample.column
      let opened = try opened(
        sample.body, source: [sample.removed],
        inserting(sample.text, ofLine: 0, at: columns, line: 0))
      let source = opened.surface.rows.source(row: 0, in: opened.document.text).source
      let dots = LineDecor(source, schemes: .all).whitespace.flatMap { run in
        (0..<run.count).map { ShownOffset(0).distance(to: run.lowerBound) + $0 }
      }
      XCTAssertEqual(dots, sample.dots, "「\(sample.body)」へ「\(sample.removed.prefix(24))」")
    }
  }

  func testTheBodyKeepsItsSyntaxColorsAroundAnInsertion() throws {
    let opened = try open("let abc = 1 // note\n", size: CGSize(width: 800, height: 200))
    let inks = {
      try self.drawing(opened).glyphs.sorted { $0.rect.x < $1.rect.x }.map(\.color)
    }
    let plain = try inks()
    XCTAssertGreaterThan(Set(plain).count, 2, "前提: 構文の色がある")
    let source = InsertedText()
    _ = source.lines(["XYZ"])
    _ = source.setRole(.string, line: 0)
    opened.surface.setPresentation(
      colored,
      rows: SurfaceRows(
        sources: [source],
        insertedCharacters: inserting(0..<3, ofLine: 0, at: 5..<6, line: 0)))
    let colors = try inks()
    XCTAssertEqual(Array(colors[..<4]), Array(plain[..<4]))
    XCTAssertEqual(Array(colors[7...]), Array(plain[4...]))
    XCTAssertEqual(Set(colors[4..<7]).count, 1)
    XCTAssertFalse(plain.contains(colors[4]), "差し込んだ字は、見え方の役割の色")
  }

  func testSelectionsAndHighlightsAndUnderlinesSkipTheInsertion() throws {
    for inserted in ["old", "אבג"] {
      let url = "https://example.com/path"
      let opened = try opened(
        "a \(url) b\n", source: [inserted], inserting(0..<3, ofLine: 0, at: 10..<10, line: 0))
      let surface = opened.surface
      surface.updateFocus(true)
      let range = NSRange(location: 2, length: url.utf16.count)
      surface.selectedRange = range
      surface.setHighlights([range], for: .findMatch)
      let view = surface.placed.view
      view.pointer.updatePointer(
        at: view.convert(point(opened, row: 0, column: 5), to: nil), flags: .command, of: surface,
        in: view)
      let drawing = try drawing(opened)
      let cell = Float(surface.config.cell)
      let left = Float(surface.surfaceLayout.column)
      let columns = { (shapes: [Drawn]) in
        shapes.map { shape in
          [shape.rect.x, shape.rect.x + shape.rect.z].map { ($0 / 2 - left) / cell }
        }
      }
      for (name, shapes) in [
        ("選択", drawing.selections), ("強調", drawing.highlights), ("下線", drawing.decorations),
      ] {
        let actual = columns(shapes)
        XCTAssertEqual(actual.map { $0.map { $0.rounded() } }, [[2, 10], [13, 29]], name)
        for edge in actual.joined() { XCTAssertEqual(edge, edge.rounded(), accuracy: 0.1, name) }
      }
    }
  }

  func testTheDragImageSurroundsTheWholeSelection() throws {
    let opened = try opened(
      "שלום עולם\n", source: ["אב"], inserting(0..<2, ofLine: 0, at: 4..<4, line: 0))
    let surface = opened.surface
    surface.updateFocus(true)
    let range = NSRange(location: 0, length: 9)
    surface.selectedRange = range
    let selections = try drawing(opened).selections.map(\.rect)
    XCTAssertEqual(selections.count, 2, "前提: 選択の地が分かれる")
    let frame = surface.placed.view.dragImage(range, opened.document.text, surface).0
    XCTAssertEqual(
      Float(frame.minX), try XCTUnwrap(selections.map(\.x).min()) / 2, accuracy: 0.5)
    XCTAssertEqual(
      Float(frame.maxX), try XCTUnwrap(selections.map { $0.x + $0.z }.max()) / 2, accuracy: 0.5)
  }
}
