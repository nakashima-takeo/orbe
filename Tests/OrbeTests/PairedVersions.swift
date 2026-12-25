import OrbeEditorCore
import XCTest

@testable import Orbe

struct PairedVersions {
  private var generator: SplitMix
  private var serial = 0

  init(seed: UInt64) { generator = SplitMix(seed: seed) }

  mutating func lines(_ count: Int) -> [String] { (0..<count).map { _ in line() } }

  mutating func edited(_ lines: [String]) -> [String] {
    lines.flatMap { line -> [String] in
      switch generator.next(below: 10) {
      case 0..<5: [line]
      case 5..<8: [String(line.dropLast(3)) + number()]
      case 8: [line, self.line()]
      default: []
      }
    }
  }

  private mutating func line() -> String {
    serial += 1
    let name = String(UnicodeScalar(UInt8(97 + generator.next(below: 26)))) + String(serial)
    return "let \(name) = value(of: \(name)) + \(number())"
  }

  private mutating func number() -> String { String(100 + generator.next(below: 900)) }
}

extension LineCorrespondence {
  init(from old: [String], to new: [String]) {
    self.init(LineComparison(from: old, to: new))
  }
}

extension LineComparison {
  init(from old: [String], to new: [String]) {
    self.init(
      old: TextRope(old.joined(separator: "\n")), new: TextRope(new.joined(separator: "\n")),
      for: .diff)
  }
}

extension DiffRows.Side {
  init(_ lines: [String]) { self.init(TextRope(lines.joined(separator: "\n"))) }
}

struct InlineRow: Equatable {
  let position: LineRow
  let source: Int?
  let line: Int
  let style: Int?
  let otherLine: Int?
  let selectGroup: Int?
  let override: Int?

  var diffLine: DiffLine { DiffLine(version: source == nil ? .new : .old, line: line) }
  var oldLine: Int? { source == nil ? otherLine : line }

  var number: NumberSelectRow {
    source.map { .inserted(source: $0, line: line) } ?? .document(line)
  }

  static func all(_ rows: SurfaceRows, lines count: Int) -> [InlineRow] {
    var inserted: [Int: [InsertedLine]] = [:]
    for insertion in rows.insertions {
      if case .lines(let lines) = insertion.content {
        inserted[insertion.line, default: []] += lines
      }
    }
    return (0...count).flatMap { line -> [InlineRow] in
      let above = inserted[line] ?? []
      var result = above.enumerated().map { index, row in
        InlineRow(
          position: LineRow(line: line, offset: index - above.count), source: row.source,
          line: row.line ?? -1, style: row.style, otherLine: nil,
          selectGroup: row.numberSelectGroup, override: row.override)
      }
      guard line < count else { return result }
      let span = rows.spans.last { $0.line <= line } ?? LineSpan(line: 0)
      result.append(
        InlineRow(
          position: LineRow(line: line), source: nil, line: line, style: span.style,
          otherLine: span.otherNumber.map { $0 - 1 + line - span.line },
          selectGroup: span.numberSelectGroup, override: span.override))
      return result
    }
  }
}

enum SideItem: Equatable, CustomStringConvertible {
  case row(InlineRow, text: String?)
  case band(Int)
  case zone(ObjectIdentifier)
  case gap(ObjectIdentifier)

  var row: InlineRow? { if case .row(let row, _) = self { row } else { nil } }
  var text: String? { if case .row(_, let text) = self { text } else { nil } }
  var isPad: Bool { row != nil && text == nil }
  var description: String {
    switch self {
    case .row(_, let text): text ?? "詰め物"
    case .band(let band): "帯 \(band)"
    case .zone: "絵"
    case .gap: "空き"
    }
  }

  static func all(
    _ rows: SurfaceRows, document: [String], middle: [String] = []
  ) -> [SideItem] {
    let boundaries = rows.insertions.map(\.line)
    XCTAssertEqual(boundaries, boundaries.sorted(), "差し込みは境の昇順")
    var rest = InlineRow.all(rows, lines: document.count).map { row in
      let text = row.source == nil ? document[row.line] : row.line < 0 ? nil : middle[row.line]
      return SideItem.row(row, text: text)
    }[...]
    var items: [SideItem] = []
    for insertion in rows.insertions {
      let above = rest.prefix { ($0.row?.position.line ?? 0) < insertion.line }
      items += above
      rest = rest.dropFirst(above.count)
      switch insertion.content {
      case .lines(let lines):
        items += rest.prefix(lines.count)
        rest = rest.dropFirst(lines.count)
      case .rowBand(let band): items.append(.band(band))
      case .zone(let zone): items.append(.zone(ObjectIdentifier(zone)))
      case .gap(let zone): items.append(.gap(ObjectIdentifier(zone)))
      }
    }
    return items + rest
  }
}

struct RewrittenLine: Equatable {
  let before: String
  let after: String

  init(
    _ text: String, _ spans: ArraySlice<SurfaceCharacters.Span>,
    _ inserted: InsertedCharacters.Line?, source: (InsertedCharacters.Row) -> String
  ) {
    var pieces: [(text: [UInt16], style: Int?)] = []
    let units = Array(text.utf16)
    let origin = inserted.map { Array(source($0.row).utf16) } ?? []
    let insertions = Dictionary(
      grouping: inserted?.spans ?? [], by: { $0.columns.lowerBound })
    for column in 0...units.count {
      for span in insertions[column] ?? [] { pieces.append((Array(origin[span.text]), span.style)) }
      guard column < units.count else { break }
      pieces.append(([units[column]], spans.first { $0.columns.contains(column) }?.style))
    }
    let side = { (hidden: Int) in
      String(decoding: pieces.filter { $0.style != hidden }.flatMap(\.text), as: UTF16.self)
    }
    before = side(DiffStyle.addedCharacters)
    after = side(DiffStyle.removedCharacters)
  }

  init(before: String, after: String) {
    self.before = before
    self.after = after
  }
}
