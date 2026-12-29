import AppKit
import OrbeEditorCore

struct ZoneHits {
  struct Button {
    var id: AnyHashable
    var frame: CGRect
    var cursor: NSCursor
    var linkPreview: String?
  }

  struct Field {
    var frame: CGRect
    var field: ZoneTextField
  }

  struct Line {
    var text: AnyHashable
    var origin: CGPoint
    var ascent: CGFloat
    var descent: CGFloat
    var layout: ZoneTextLayout.TypesetLine

    var range: NSRange { layout.range }

    var band: ClosedRange<CGFloat> { (origin.y - ascent)...(origin.y + descent) }

    func offset(atX x: CGFloat) -> Int { layout.offset(atX: x - origin.x) }

    func x(of offset: Int) -> CGFloat { origin.x + layout.x(of: offset) }

    func moved(by offset: CGPoint) -> Line {
      var line = self
      line.origin = CGPoint(x: origin.x + offset.x, y: origin.y + offset.y)
      return line
    }
  }

  struct Text {
    var rope: TextRope
    var lines: Range<Int>
  }

  struct Layer {
    var buttons: [Button] = []
    var fields: [Field] = []
    var lines: [Line] = []
    var texts: [AnyHashable: Text] = [:]
  }

  struct Placed {
    var origin: CGPoint
    var layer: ZoneLayer
    var hits: Layer

    func local(_ point: CGPoint) -> CGPoint {
      CGPoint(x: point.x - origin.x, y: point.y - origin.y)
    }
  }

  var layers: [Placed] = []
  var look: ZonePainter.LookKey?
  var labels: [ZoneLabelKey: [ZonePainter.Glyphs]] = [:]

  var fields: [Field] {
    layers.flatMap { placed in
      placed.hits.fields.map {
        Field(frame: $0.frame.offsetBy(dx: placed.origin.x, dy: placed.origin.y), field: $0.field)
      }
    }
  }

  func field(at point: CGPoint) -> Field? {
    for placed in layers.reversed() {
      let local = placed.local(point)
      if let field = placed.hits.fields.last(where: { $0.frame.contains(local) }) {
        return Field(
          frame: field.frame.offsetBy(dx: placed.origin.x, dy: placed.origin.y), field: field.field)
      }
    }
    return nil
  }

  func button(at point: CGPoint) -> Button? {
    for placed in layers.reversed() {
      let local = placed.local(point)
      if var button = placed.hits.buttons.last(where: { $0.frame.contains(local) }) {
        button.frame = button.frame.offsetBy(dx: placed.origin.x, dy: placed.origin.y)
        return button
      }
    }
    return nil
  }

  func buttonFrame(of id: AnyHashable) -> CGRect? {
    for placed in layers.reversed() {
      if let button = placed.hits.buttons.last(where: { $0.id == id }) {
        return button.frame.offsetBy(dx: placed.origin.x, dy: placed.origin.y)
      }
    }
    return nil
  }

  func text(at point: CGPoint) -> (AnyHashable, Int)? {
    let slop: CGFloat = 4
    for placed in layers.reversed() {
      let local = placed.local(point)
      if let line = placed.hits.lines.last(where: {
        $0.band.contains(local.y) && local.x >= $0.origin.x - slop
          && local.x <= $0.origin.x + $0.layout.width + slop
      }) {
        return (line.text, line.offset(atX: local.x))
      }
    }
    return nil
  }

  func layer(containing text: AnyHashable) -> Placed? {
    layers.first { $0.hits.texts[text] != nil }
  }

  func rope(of text: AnyHashable) -> TextRope? {
    layer(containing: text)?.hits.texts[text]?.rope
  }

  func lines(of text: AnyHashable) -> [Line] {
    guard let placed = layer(containing: text), let found = placed.hits.texts[text] else {
      return []
    }
    return placed.hits.lines[found.lines].map { $0.moved(by: placed.origin) }
  }

  func offset(in text: AnyHashable, at point: CGPoint) -> Int? {
    let candidates = lines(of: text)
    guard let first = candidates.first, let last = candidates.last else { return nil }
    if point.y < first.band.lowerBound { return first.range.location }
    if point.y > last.band.upperBound { return NSMaxRange(last.range) }
    let line =
      candidates.first { $0.band.contains(point.y) }
      ?? candidates.min { abs($0.origin.y - point.y) < abs($1.origin.y - point.y) }!
    return line.offset(atX: point.x)
  }
}

struct ZoneLabelKey: Hashable {
  let units: [[UInt16]]
  let fonts: [CTFont]

  init(_ runs: [ZoneTextRun]) {
    units = runs.map { Array($0.string.utf16) }
    fonts = runs.map { $0.font as CTFont }
  }
}

extension ZoneHits {
  func hasSameTargets(as other: ZoneHits) -> Bool {
    layers.count == other.layers.count
      && zip(layers, other.layers).allSatisfy { mine, theirs in
        mine.origin == theirs.origin
          && (mine.layer === theirs.layer || mine.hits.hasSameTargets(as: theirs.hits))
      }
  }
}

extension ZoneHits.Layer {
  func hasSameTargets(as other: ZoneHits.Layer) -> Bool {
    buttons.elementsEqual(other.buttons) {
      $0.id == $1.id && $0.frame == $1.frame && $0.cursor === $1.cursor
        && $0.linkPreview == $1.linkPreview
    }
      && fields.elementsEqual(other.fields) { $0.frame == $1.frame && $0.field === $1.field }
      && lines.elementsEqual(other.lines) {
        $0.text == $1.text && $0.origin == $1.origin && $0.ascent == $1.ascent
          && $0.descent == $1.descent && $0.layout.width == $1.layout.width && $0.range == $1.range
      }
  }
}
