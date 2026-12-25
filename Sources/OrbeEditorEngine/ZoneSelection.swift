import AppKit
import OrbeEditorCore
import simd

struct ZoneTextSelection: Equatable {
  var zone: ObjectIdentifier
  var text: AnyHashable
  var cursor: Cursor

  var range: NSRange { cursor.selection }

  func contains(zone: ObjectIdentifier, text: AnyHashable, offset: Int) -> Bool {
    self.zone == zone && self.text == text
      && (NSLocationInRange(offset, range) || offset == NSMaxRange(range))
  }

  enum Repaint {
    case unchanged
    case moved
    case lost
  }

  struct Press {
    var zone: ObjectIdentifier
    var text: AnyHashable
    var offset: Int
    var clicks: Int
    var extending: Bool
  }

  static func pressed(_ press: Press, in hits: ZoneHits, current: ZoneTextSelection?)
    -> ZoneTextSelection?
  {
    guard let rope = hits.rope(of: press.text) else { return nil }
    if press.extending, var current, current.zone == press.zone, current.text == press.text {
      current.cursor = extend(current.cursor, to: press.offset, rope)
      return current
    }
    let cursor: Cursor
    switch press.clicks {
    case ...1: cursor = Cursor(press.offset)
    case 2: cursor = EditCommands.wordSelection(at: press.offset, rope)
    default:
      let row = rope.row(containing: press.offset)
      let range = NSRange(
        location: rope.lineStart(row), length: rope.lineEnd(row) - rope.lineStart(row))
      cursor = Cursor(selectionStart: range, unit: .line, position: NSMaxRange(range))
    }
    return ZoneTextSelection(zone: press.zone, text: press.text, cursor: cursor)
  }

  func extended(toward point: CGPoint, in hits: ZoneHits) -> ZoneTextSelection? {
    guard let rope = hits.rope(of: text), let offset = hits.offset(in: text, at: point) else {
      return nil
    }
    var next = self
    next.cursor = Self.extend(cursor, to: offset, rope)
    return next
  }

  func selectingAll(in hits: ZoneHits) -> ZoneTextSelection? {
    guard let rope = hits.rope(of: text) else { return nil }
    var next = self
    next.cursor = .selecting(NSRange(location: 0, length: rope.length))
    return next
  }

  func selectedText(in hits: ZoneHits) -> String? {
    guard range.length > 0, let rope = hits.rope(of: text) else { return nil }
    return rope.substring(range)
  }

  func menuSelection(at point: CGPoint, in hits: ZoneHits) -> ZoneMenuSelection? {
    guard let selected = selectedText(in: hits) else { return nil }
    let at = hits.button(at: point).map { CGPoint(x: point.x, y: $0.frame.midY) } ?? point
    let spot = hits.text(at: at)
    return ZoneMenuSelection(
      id: text, text: selected,
      containsPoint: spot.map { contains(zone: zone, text: $0.0, offset: $0.1) } ?? false)
  }

  func repaint(_ hits: ZoneHits, previous: ZoneHits) -> Repaint {
    let placed = hits.layer(containing: text)
    if let placed, let before = previous.layer(containing: text),
      placed.layer === before.layer, placed.origin == before.origin
    {
      return .unchanged
    }
    guard let rope = placed?.hits.texts[text]?.rope,
      NSMaxRange(cursor.selectionStart) <= rope.length, cursor.position <= rope.length
    else { return .lost }
    return .moved
  }

  func rects(in hits: ZoneHits) -> [CGRect] {
    let range = range
    guard range.length > 0 else { return [] }
    var rects: [CGRect] = []
    for line in hits.lines(of: text) {
      let lower = max(range.location, line.range.location)
      let upper = min(NSMaxRange(range), NSMaxRange(line.range))
      guard lower < upper else { continue }
      let x0 = line.x(of: lower)
      let x1 = line.x(of: upper)
      rects.append(
        CGRect(
          x: x0, y: line.band.lowerBound, width: x1 - x0,
          height: line.band.upperBound - line.band.lowerBound))
    }
    return rects
  }

  private static func extend(_ cursor: Cursor, to offset: Int, _ rope: TextRope) -> Cursor {
    switch cursor.unit {
    case .character: cursor.moved(to: offset, extending: true)
    case .word: EditCommands.extendByWord(cursor, to: offset, rope)
    case .line: EditCommands.extendByLine(cursor, toRow: rope.row(containing: offset), rope)
    }
  }
}

extension MetalTextSurface {
  func beginZoneSelection(
    _ entry: ZoneEntry, text: AnyHashable, offset: Int, clicks: Int, extending: Bool
  ) {
    let press = ZoneTextSelection.Press(
      zone: ObjectIdentifier(entry.zone), text: text, offset: offset, clicks: clicks,
      extending: extending)
    guard let selection = ZoneTextSelection.pressed(press, in: entry.hits, current: zoneSelection)
    else { return }
    transact {
      zoneSelection = selection
      setPrimary(.zoneText)
      publishZoneSelection()
    }
  }

  func extendZoneSelection(to point: CGPoint, position: SIMD2<Double>? = nil) {
    guard let selection = zoneSelection, let entry = zones[selection.zone],
      let local = zonePoint(point, in: selection.zone, position: position),
      let next = selection.extended(toward: local, in: entry.hits), next != selection
    else { return }
    transact {
      zoneSelection = next
      publishZoneSelection()
    }
  }

  func selectAllZoneText() {
    guard let selection = zoneSelection, let entry = zones[selection.zone],
      let next = selection.selectingAll(in: entry.hits)
    else { return }
    transact {
      zoneSelection = next
      publishZoneSelection()
    }
  }

  var zoneSelectedText: String? {
    guard let selection = zoneSelection, let entry = zones[selection.zone] else { return nil }
    return selection.selectedText(in: entry.hits)
  }

  func clearZoneSelection() {
    guard zoneSelection != nil else { return }
    zoneSelection = nil
    transaction?.writes.append { $0.zoneSelection = nil }
  }

  func validateZoneSelection(_ entry: ZoneEntry, previous: ZoneHits) {
    guard let selection = zoneSelection else { return }
    switch selection.repaint(entry.hits, previous: previous) {
    case .unchanged: break
    case .moved: publishZoneSelection()
    case .lost: setPrimary(.body)
    }
  }

  func publishZoneSelection() {
    guard let selection = zoneSelection, let entry = zones[selection.zone] else { return }
    let material = ZoneSelectionMaterial(
      zone: selection.zone, rects: selection.rects(in: entry.hits), focused: focused)
    transaction?.writes.append { $0.zoneSelection = material }
  }

  func zoneSelectionFocusDidChange() {
    guard zoneSelection != nil else { return }
    publishZoneSelection()
  }
}
