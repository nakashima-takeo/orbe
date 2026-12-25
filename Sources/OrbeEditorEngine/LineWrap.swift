import CoreText
import Foundation
import OrbeEditorCore

enum LineWrap {
  struct Metrics {
    let font: CTFont
    let width: CGFloat
    let tabWidth: CGFloat
    let ascii: [CGFloat]
    let omittedWidth: (Int) -> CGFloat

    init(
      font: CTFont, width: CGFloat, tabWidth: CGFloat, ascii: [CGFloat]? = nil,
      omittedWidth: @escaping (Int) -> CGFloat
    ) {
      self.font = font
      self.width = width
      self.tabWidth = tabWidth
      self.ascii = ascii ?? GlyphFonts.asciiWidths(font)
      self.omittedWidth = omittedWidth
    }
  }

  enum Kind {
    case none
    case before
    case after
    case ideographic
  }

  struct Resume: Sendable {
    let old: WrappedLine
    let edited: ShownOffset

    func kept(indent: Float) -> WrappedLine {
      guard old.indent == indent else { return WrappedLine(starts: [], indent: indent, ends: []) }
      let kept = old.ends.firstIndex { $0 >= edited } ?? old.ends.count
      return WrappedLine(
        starts: Array(old.starts[..<kept]), indent: indent, ends: Array(old.ends[..<kept]))
    }
  }

  static func wrap(
    _ shown: LineShaper.Displayed, _ metrics: Metrics, resuming: Resume? = nil
  ) -> WrappedLine? {
    let units = shown.units
    let count = units.count
    let width = metrics.width
    let boxes = shown.boxes
    if shown.omitted == 0, boxes.isEmpty, fitsASCII(units, metrics) { return nil }
    let glyphs: GlyphFonts.Glyphs? =
      isASCII(units, besides: boxes.count) ? nil : GlyphFonts.glyphs(units, font: metrics.font)
    let tab = metrics.tabWidth
    var nextBox = 0
    func advance(_ index: Int, at x: CGFloat) -> CGFloat? {
      let unit = units[index]
      if unit == 0x09 { return tabAdvance(at: x, tab) }
      if unit == 0xFFFC, let box = boxWidth(at: index, boxes, next: &nextBox, metrics.ascii) {
        return box
      }
      guard let glyphs else { return metrics.ascii[Int(unit) - 0x20] }
      return glyphs.width(at: index)
    }
    let indent = indentWidth(units, advance: advance, width: width)
    let mark = shown.omitted > 0 ? metrics.omittedWidth(shown.omitted) : 0
    var result =
      resuming.map { $0.kept(indent: indent) } ?? WrappedLine(starts: [], indent: indent, ends: [])
    var segment = result.starts.last?.index ?? 0
    var limit = result.starts.isEmpty ? width : width - CGFloat(indent)
    var x: CGFloat = 0
    var opportunity: Int?
    var previous = Kind.none
    var index = segment
    while index <= count {
      let isMark = index == count
      guard !isMark || mark > 0 else { break }
      guard let w = isMark ? mark : advance(index, at: x) else {
        index += 1
        continue
      }
      let kind = isMark ? Kind.ideographic : self.kind(units, at: index)
      if index > segment, isMark || canBreak(after: previous, before: units[index], kind) {
        opportunity = index
      }
      if index > segment, x + w > limit {
        let cut = opportunity ?? index
        result.starts.append(ShownOffset(cut))
        var end = index + 1
        while end < count, advance(end, at: 0) == nil { end += 1 }
        result.ends.append(ShownOffset(isMark ? count + shown.omitted : end))
        segment = cut
        index = cut
        x = 0
        opportunity = nil
        limit = width - CGFloat(indent)
        continue
      }
      x += w
      previous = kind
      index += 1
    }
    return result.starts.isEmpty ? nil : result
  }

  private static func boxWidth(
    at index: Int, _ boxes: [LineShaper.Box], next: inout Int, _ ascii: [CGFloat]
  ) -> CGFloat? {
    let found =
      next < boxes.count && boxes[next].index == index ? next : boxes.firstBox(atOrAfter: index)
    guard found < boxes.count, boxes[found].index == index else { return nil }
    next = found + 1
    return LineShaper.boxWidth(boxes[found].unit, ascii: ascii)
  }

  static func isASCII(_ units: ContiguousArray<UInt16>, besides boxes: Int) -> Bool {
    var marks = 0
    for unit in units {
      if unit == 0xFFFC {
        marks += 1
      } else if unit != 0x09, !(0x20...0x7E).contains(unit) {
        return false
      }
    }
    return marks == boxes
  }

  static func tabAdvance(at x: CGFloat, _ tab: CGFloat) -> CGFloat {
    tab > 0 ? (floor(x / tab + 1e-6) + 1) * tab - x : 0
  }

  static func fitsASCII(_ units: some Collection<UInt16>, _ metrics: Metrics) -> Bool {
    var x: CGFloat = 0
    let tab = metrics.tabWidth
    for unit in units {
      if unit == 0x09 {
        x += tabAdvance(at: x, tab)
      } else if (0x20...0x7E).contains(unit) {
        x += metrics.ascii[Int(unit) - 0x20]
      } else {
        return false
      }
      if x > metrics.width { return false }
    }
    return true
  }

  private static func indentWidth(
    _ units: ContiguousArray<UInt16>, advance: (Int, CGFloat) -> CGFloat?, width: CGFloat
  ) -> Float {
    var x: CGFloat = 0
    for (index, unit) in units.enumerated() {
      guard unit == 0x20 || unit == 0x09 else {
        return x > width / 2 ? 0 : Float(x)
      }
      x += advance(index, x) ?? 0
    }
    return 0
  }

  static func canBreak(after previous: Kind, before unit: UInt16, _ kind: Kind) -> Bool {
    guard unit != 0x20 else { return false }
    return (previous == .after && kind != .after) || (previous != .before && kind == .before)
      || (previous == .ideographic && kind != .after)
      || (kind == .ideographic && previous != .before)
  }

  static func kind(_ units: ContiguousArray<UInt16>, at index: Int) -> Kind {
    let unit = units[index]
    if UTF16.isLeadSurrogate(unit), index + 1 < units.count,
      UTF16.isTrailSurrogate(units[index + 1])
    {
      let scalar = 0x10000 + (UInt32(unit) - 0xD800) << 10 + (UInt32(units[index + 1]) - 0xDC00)
      return (0x20000...0x3FFFF).contains(scalar) ? .ideographic : .none
    }
    return kind(of: unit)
  }

  static func kind(of unit: UInt16) -> Kind { kinds[Int(unit)] }

  private static let kinds: [Kind] = {
    var table = [Kind](repeating: .none, count: 0x10000)
    for range in [
      0x3000...0x303F, 0x3040...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
      0xF900...0xFAFF, 0xFF00...0xFFEF,
    ] {
      for unit in range { table[unit] = .ideographic }
    }
    for unit in breakBefore.utf16 { table[Int(unit)] = .before }
    for unit in breakAfter.utf16 { table[Int(unit)] = .after }
    return table
  }()

  static let breakAfter =
    " \t})]?|/&.,;¢°′″‰℃、。｡､￠，．：；？！％・･ゝゞヽヾーァィゥェォッャュョヮヵヶぁぃぅぇぉっゃゅょゎゕゖㇰㇱㇲㇳㇴㇵㇶㇷㇸㇹㇺㇻㇼㇽㇾㇿ々〻ｧｨｩｪｫｬｭｮｯｰ”〉》」』】〕）］｝｣"

  static let breakBefore = "([{‘“〈《「『【〔（［｛｢£¥＄￡￥+＋"
}

extension LineWrap {
  static func wrap(
    rows: Range<Int>, in text: TextRope, _ metrics: Metrics, resuming: Resume? = nil
  ) -> [WrappedLine?] {
    precondition(resuming == nil || rows.count == 1, "前の折り返しを引き継ぐのは行 1 つ")
    let heads = text.lineHeads(rows, limit: LineShaper.headLimit + 1)
    var result: [WrappedLine?] = []
    result.reserveCapacity(rows.count)
    for index in 0..<rows.count {
      var head = heads.head(index)
      var complete = heads.isComplete(index)
      if complete {
        if head.last == 0x0A { head = head.dropLast() }
        if head.last == 0x0D { head = head.dropLast() }
        complete = head.count <= LineShaper.headLimit
        if complete, fitsASCII(head, metrics) {
          result.append(nil)
          continue
        }
      }
      let row = rows.lowerBound + index
      let source =
        complete
        ? LineShaper.Source(head: ContiguousArray(head), length: head.count)
        : LineShaper.source(
          start: heads.starts[index],
          next: row + 1 < text.lineCount ? heads.starts[index + 1] : nil, in: text)
      result.append(wrap(LineShaper.display(source), metrics, resuming: resuming))
    }
    return result
  }
}
