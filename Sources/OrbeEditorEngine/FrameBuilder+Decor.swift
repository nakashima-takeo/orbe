import Foundation
import OrbeEditorCore

struct LineDecor: Sendable {
  var whitespace: [Range<ShownOffset>]
  var links: [Range<ShownOffset>]

  init(_ source: LineShaper.Source, schemes: LinkDetector.Schemes) {
    let line = source.body
    let runs = WhitespaceRuns.runs(in: line)
    whitespace =
      source.map.insertions.isEmpty
      ? runs.map(source.offsets)
      : (runs.flatMap { source.map.shown(ofColumns: $0, in: .whole) } + source.insertedWhitespace)
        .sorted { $0.lowerBound < $1.lowerBound }
    links =
      !schemes.isEmpty && LinkDetector.mayContainLinks(line, schemes: schemes)
      ? LinkDetector.links(in: String(decoding: line, as: UTF16.self), schemes: schemes).map {
        source.map.shown(
          ofColumn: $0.range.location)..<source.map.shown(
            ofColumn: NSMaxRange($0.range), upstream: true)
      } : []
  }

  init(whitespace: [Range<ShownOffset>], links: [Range<ShownOffset>]) {
    self.whitespace = whitespace
    self.links = links
  }

  static let empty = LineDecor(whitespace: [], links: [])

  func segment(_ range: Range<ShownOffset>) -> LineDecor {
    guard
      range.lowerBound > 0 || whitespace.last.map({ $0.upperBound > range.upperBound }) == true
        || links.contains(where: { $0.upperBound > range.upperBound })
    else { return self }
    let base = range.lowerBound
    return LineDecor(
      whitespace: whitespace.compactMap { run in
        let clipped = run.clamped(to: range)
        return clipped.isEmpty ? nil : clipped.relative(to: base)
      },
      links: links.filter { $0.upperBound > range.lowerBound && $0.lowerBound < range.upperBound }
        .map { $0.relative(to: base) })
  }

  var needsCarets: Bool { !whitespace.isEmpty || !links.isEmpty }

  var weight: Int { 1 + whitespace.count + links.count }
}

extension FrameBuilder {
  func drawWhitespace(
    _ line: LaidOutLine, rowTop: Double, window: ClosedRange<ShownOffset>?, _ c: Context
  ) {
    let g = c.g
    let originX = c.originX
    let s = g.scale
    guard let carets = line.carets, let window else { return }
    let diameter = Double(c.config.decorations.whitespaceDiameter) * s
    let middle = rowTop + g.lineHeight / 2
    for run in line.decor.whitespace where run.upperBound > window.lowerBound {
      if run.lowerBound > window.upperBound { break }
      for index in max(
        run.lowerBound, window.lowerBound)..<min(run.upperBound, window.upperBound + 1)
      {
        let center = originX + Double(carets.x(at: index) + carets.x(at: index + 1)) / 2 * s
        decorShapes.append(
          ShapeInstance(
            rect: SIMD4(
              Float(center - diameter / 2), Float(middle - diameter / 2), Float(diameter),
              Float(diameter)),
            color: c.palette.whitespace.packed, radius: Float(diameter / 2), kind: 0))
      }
    }
  }

  func hoveredLink(in rows: [RowInFrame], row: Int, _ c: Context) -> Range<Int>? {
    guard let pointer = c.linkPointer else { return nil }
    let g = c.g
    for item in rows where item.row == row {
      let top = g.segmentTop(item.row, item.segment)
      guard pointer.y >= top, pointer.y < top + g.lineHeight, let carets = item.laid.carets else {
        continue
      }
      let originX = c.indented(item.indent).originX
      for link in item.laid.decor.links {
        let shown = link.absolute(from: item.range.start)
        let columns = item.map.column(at: shown.lowerBound)..<item.map.column(at: shown.upperBound)
        let parts = item.map.shown(ofColumns: columns, in: item.range)
        for extent in parts.flatMap(carets.segments) {
          let left = originX + Double(extent.lowerBound) * g.scale
          let right = originX + Double(extent.upperBound) * g.scale
          if pointer.x >= left, pointer.x < right { return columns }
        }
      }
    }
    return nil
  }

  func drawLinkUnderline(
    _ row: RowInFrame, link: Range<Int>, rowTop: Double, window: ClosedRange<ShownOffset>?,
    _ c: Context
  ) {
    let g = c.g
    let originX = c.originX
    let s = g.scale
    guard let carets = row.laid.carets, let window else { return }
    let baseline = rowTop + (Double(c.config.baseline) * s).rounded()
    let top = (baseline + Double(c.config.decorations.linkUnderlineOffset) * s).rounded()
    let thickness = max(
      1, (Double(c.config.decorations.linkUnderlineThickness) * s).rounded())
    let location = row.start + link.lowerBound
    let role = c.roles.roles(in: NSRange(location: location, length: 1)).first?.role
    for part in row.map.shown(ofColumns: link, in: row.range)
    where part.upperBound > window.lowerBound && part.lowerBound <= window.upperBound {
      for extent in carets.segments(in: part) {
        let left = (originX + Double(extent.lowerBound) * s).rounded()
        let right = (originX + Double(extent.upperBound) * s).rounded()
        decorShapes.append(
          ShapeInstance(
            rect: SIMD4(Float(left), Float(top), Float(right - left), Float(thickness)),
            color: c.palette.ink(role).color.packed, radius: 0, kind: 0))
      }
    }
  }
}
