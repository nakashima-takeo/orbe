import AppKit
import OrbeEditorCore

extension MouseSelection {
  func press(_ target: SurfaceTarget, _ event: NSEvent) {
    guard let surface else { return }
    switch target {
    case .zoneText(let entry, let text, let offset):
      drag = .zoneText
      surface.beginZoneSelection(
        entry, text: text, offset: offset, clicks: event.clickCount,
        extending: event.modifierFlags.contains(.shift))
    case .leadingMark(let spot):
      drag = .leadingMark
      surface.beginLeadingMarkDrag(spot)
    case .foldBand(let index):
      drag = .foldBand(index, surface.rows.fold(index))
    case .gutterButton(let id):
      drag = .gutterButton(id, rowsVersion: surface.rows.version)
    case .numberSelect(let spot):
      if surface.pressNumberSelect(spot, extending: event.modifierFlags.contains(.shift)) {
        drag = .numberSelect
      }
    case .button(let entry, let button):
      let zone = ObjectIdentifier(entry.zone)
      drag = .button(
        ZonePress(
          zone: zone, id: button.id, down: event.locationInWindow,
          text: surface.zonePoint(point, in: zone).flatMap { entry.hits.text(at: $0) }))
    case .body, .zoneSpace, .field, .rowBand, .gutterSpace: break
    }
  }

  func updatePointer(
    at windowPoint: NSPoint, flags: NSEvent.ModifierFlags, of surface: MetalTextSurface,
    in view: NSView
  ) {
    let point = surface.local(view.convert(windowPoint, from: nil))
    if surface.bounds.contains(point) {
      switch surface.target(at: point) {
      case .body: break
      case .button(_, let button):
        surface.setLinkPointer(nil)
        return button.cursor.set()
      case .leadingMark, .foldBand, .gutterButton, .numberSelect:
        surface.setLinkPointer(nil)
        return NSCursor.pointingHand.set()
      case .rowBand, .gutterSpace:
        surface.setLinkPointer(nil)
        return NSCursor.arrow.set()
      case .field, .zoneText, .zoneSpace:
        surface.setLinkPointer(nil)
        return NSCursor.iBeam.set()
      }
    }
    let hit = surface.bounds.contains(point) ? surface.hit(point) : nil
    let armed = flags.contains(.command) && hit?.area == .text
    surface.setLinkPointer(armed && surface.focused ? point : nil)
    guard let hit else { return }
    if hit.area != .text {
      NSCursor.arrow.set()
    } else if armed, surface.focused, surface.link(at: point) != nil {
      NSCursor.pointingHand.set()
    } else {
      NSCursor.iBeam.set()
    }
  }

  func hoveredLink(
    at windowPoint: NSPoint, flags: NSEvent.ModifierFlags, of surface: MetalTextSurface,
    in view: NSView
  ) -> (url: String, requiresCommand: Bool)? {
    let point = surface.local(view.convert(windowPoint, from: nil))
    guard surface.bounds.contains(point) else { return nil }
    switch surface.target(at: point) {
    case .button(_, let button):
      return button.linkPreview.map { ($0, false) }
    case .body:
      break
    case .leadingMark, .foldBand, .gutterButton, .numberSelect, .rowBand, .gutterSpace, .field,
      .zoneText, .zoneSpace:
      return nil
    }
    guard flags.contains(.command), surface.focused,
      surface.hit(point)?.area == .text,
      let match = surface.link(at: point)
    else { return nil }
    return (match.raw, true)
  }

  func releasePress(at up: CGPoint) -> Bool {
    guard let surface else { return false }
    switch drag {
    case .button(let press):
      guard case .button(let entry, let button) = surface.target(at: up),
        ObjectIdentifier(entry.zone) == press.zone, button.id == press.id
      else { return true }
      surface.transact { entry.zone.zone(.pressed(press.id)) }
      return true
    case .leadingMark:
      surface.finishLeadingMarkDrag()
      return true
    case .foldBand(let index, let lines):
      guard case .foldBand(index) = surface.target(at: up), surface.rows.fold(index) == lines
      else { return true }
      surface.pressFoldBand(index)
      return true
    case .gutterButton(let id, let rowsVersion):
      if case .gutterButton(id) = surface.target(at: up), surface.rows.version == rowsVersion {
        surface.pressGutterButton(id)
      }
      return true
    case .numberSelect:
      surface.finishNumberSelectDrag()
      return true
    default:
      return false
    }
  }
}
