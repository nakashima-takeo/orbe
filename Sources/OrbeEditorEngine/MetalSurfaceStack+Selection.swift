import AppKit
import OrbeEditorCore

extension MetalSurfaceStack {
  var isBodyPrimary: Bool {
    place.primary == .keySurface && keySurfaceIfMounted?.primary == .body
  }

  func focusBody(of surface: (any TextSurface)?) {
    let previous = keySurfaceIfMounted
    let target = (surface as? MetalTextSurface).flatMap {
      indexBySurface[ObjectIdentifier($0)] != nil ? $0 : nil
    }
    if let target, target.primary != .body {
      target.setPrimary(.body)
    }
    makeKey(target)
    if let previous, previous !== target, previous.primary != .body {
      previous.setPrimary(.body)
    }
    place.returnPrimaryToKeySurface()
  }

  func drawnEntry(of zone: ObjectIdentifier) -> ZoneEntry? {
    guard let index = indexByZone[zone] else { return nil }
    if case .picture(let entry) = sections[index].body, ObjectIdentifier(entry.zone) == zone {
      return entry
    }
    if let entry = headers[index], ObjectIdentifier(entry.zone) == zone { return entry }
    return nil
  }

  func text(at point: CGPoint) -> (entry: ZoneEntry, spot: (text: AnyHashable, offset: Int))? {
    text(for: hit(at: point))
  }

  func text(for hit: StackHit) -> (entry: ZoneEntry, spot: (text: AnyHashable, offset: Int))? {
    guard let (entry, local) = entry(of: hit), entry.hits.button(at: local) == nil,
      let (text, offset) = entry.hits.text(at: local)
    else { return nil }
    return (entry, (text, offset))
  }

  func beginTextSelection(
    _ entry: ZoneEntry, text: AnyHashable, offset: Int, clicks: Int, extending: Bool
  ) {
    let press = ZoneTextSelection.Press(
      zone: ObjectIdentifier(entry.zone), text: text, offset: offset, clicks: clicks,
      extending: extending)
    guard let next = ZoneTextSelection.pressed(press, in: entry.hits, current: textSelection)
    else { return }
    textSelection = next
    textSelectionRects = next.rects(in: entry.hits)
    place.stackTextDidTakePrimary()
    invalidate()
  }

  func extendTextSelection(to point: CGPoint) {
    guard let selection = textSelection, let (entry, local) = local(point, in: selection.zone),
      let next = selection.extended(toward: local, in: entry.hits), next != selection
    else { return }
    textSelection = next
    textSelectionRects = next.rects(in: entry.hits)
    invalidate()
  }

  func selectAllText() {
    guard let selection = textSelection, let entry = drawnEntry(of: selection.zone),
      let next = selection.selectingAll(in: entry.hits)
    else { return }
    textSelection = next
    textSelectionRects = next.rects(in: entry.hits)
    invalidate()
  }

  var selectedText: String? {
    guard let selection = textSelection, let entry = drawnEntry(of: selection.zone) else {
      return nil
    }
    return selection.selectedText(in: entry.hits)
  }

  func clearTextSelection() {
    guard textSelection != nil else { return }
    textSelection = nil
    textSelectionRects = []
    invalidate()
  }

  func validateTextSelection(_ entry: ZoneEntry, previous: ZoneHits) {
    guard let selection = textSelection, selection.zone == ObjectIdentifier(entry.zone) else {
      return
    }
    switch selection.repaint(entry.hits, previous: previous) {
    case .unchanged: break
    case .moved:
      textSelectionRects = selection.rects(in: entry.hits)
      invalidate()
    case .lost: place.returnPrimaryToKeySurface()
    }
  }

  func dropTextSelectionIfRemoved() {
    guard let selection = textSelection, drawnEntry(of: selection.zone) == nil else { return }
    place.returnPrimaryToKeySurface()
  }

  func textSelectionFocusDidChange() {
    if textSelection != nil { invalidate() }
  }

  func textSelectionMaterial() -> StackTextSelection? {
    guard let selection = textSelection, let index = indexByZone[selection.zone],
      let entry = drawnEntry(of: selection.zone)
    else { return nil }
    return StackTextSelection(
      index: index, header: sections[index].header?.zone === entry.zone,
      rects: textSelectionRects, focused: place.isFocused)
  }

  private func local(_ point: CGPoint, in zone: ObjectIdentifier) -> (ZoneEntry, CGPoint)? {
    guard let index = indexByZone[zone], let entry = drawnEntry(of: zone) else { return nil }
    let position = place.scroll.peek(at: CACurrentMediaTime()).position.y
    let header = sections[index].header?.height ?? 0
    let placed = geometry.placement(of: index, header: header, position: position)
    let top = sections[index].header?.zone === entry.zone ? placed.headerTop : placed.top + header
    return (entry, CGPoint(x: point.x, y: point.y - CGFloat(top)))
  }
}

struct StackTextSelection: Sendable {
  var index: Int
  var header: Bool
  var rects: [CGRect]
  var focused: Bool
}
