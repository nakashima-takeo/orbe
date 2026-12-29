import AppKit
import OrbeEditorCore

enum Primary: Equatable {
  case body
  case zoneText
  case field(AnyHashable)
}

enum SurfaceTarget {
  case body
  case field(EditingSite)
  case button(ZoneEntry, ZoneHits.Button)
  case zoneText(ZoneEntry, text: AnyHashable, offset: Int)
  case zoneSpace(ZoneEntry)
  case leadingMark(LeadingMarkSpot)
  case foldBand(Int)
  case rowBand
  case gutterButton(Int)
  case gutterSpace
  case numberSelect(NumberSelectSpot)
}

extension MetalTextSurface {
  func target(at point: CGPoint) -> SurfaceTarget {
    if let spot = leadingMarkTarget(at: point) { return .leadingMark(spot) }
    guard overviewArea(at: point) == nil, point.y >= topInset else { return .body }
    let layout = surfaceLayout
    let y = Double(point.y - topInset) + scrollPosition.y
    let item = rows.item(atY: y)
    if case .band(let index) = item, rows.hasBand(index) {
      return point.x >= 0 && point.x < layout.text.maxX ? .foldBand(index) : .body
    }
    if case .block(let index) = item, case .rowBand = rows.contents[index] {
      return point.x >= 0 && point.x < layout.text.maxX ? .rowBand : .body
    }
    if !arrangement.placing.isPaired, layout.gutter.action > 0,
      point.x >= 0, point.x < layout.gutter.action
    {
      if let id = gutterButton(atGutterX: point.x, contentY: y) { return .gutterButton(id) }
      return .gutterSpace
    }
    if let spot = numberSelectTarget(at: point) { return .numberSelect(spot) }
    guard rows.hasZones, case .block(let index) = item else { return .body }
    return zoneTarget(at: point, y: y, block: index, layout: layout)
  }

  private func zoneTarget(at point: CGPoint, y: Double, block: Int, layout: SurfaceLayout)
    -> SurfaceTarget
  {
    guard case .zone(let id) = rows.contents[block], let entry = zones[id] else { return .body }
    let left = layout.text.minX
    guard point.x >= left, point.x < layout.text.maxX else { return .body }
    let local = CGPoint(x: point.x - left, y: CGFloat(y - rows.top(ofBlock: block)))
    if let field = entry.hits.field(at: local), let site = fields[field.field.id] {
      return .field(site)
    }
    if let button = entry.hits.button(at: local) { return .button(entry, button) }
    if let (text, offset) = entry.hits.text(at: local) {
      return .zoneText(entry, text: text, offset: offset)
    }
    return .zoneSpace(entry)
  }

  func zonePoint(
    _ point: CGPoint, in zone: ObjectIdentifier, position: SIMD2<Double>? = nil
  ) -> CGPoint? {
    guard let block = rows.block(ofZone: zone), zones[zone] != nil else { return nil }
    let p = position ?? scrollPosition
    return CGPoint(
      x: point.x - surfaceLayout.text.minX,
      y: CGFloat(Double(point.y - topInset) + p.y - rows.top(ofBlock: block)))
  }

  var primarySite: EditingSite? {
    switch primary {
    case .body: bodySite
    case .zoneText: nil
    case .field(let id): fields[id]
    }
  }

  func setPrimary(_ next: Primary) {
    if let place, place.keySurface === self { place.returnPrimaryToKeySurface() }
    guard next != primary else { return }
    transact {
      let leaving = primarySite
      leaving?.editor.finishComposition(.commit)
      leaving?.editor.focusDidLeave()
      let before = primary
      primary = next
      if next != .zoneText { clearZoneSelection() }
      place?.syncInputContext()
      if case .field(let id) = before, let field = fields[id]?.field {
        field.didChangePrimary?(field, false)
      }
      if case .field(let id) = next, let field = fields[id]?.field {
        field.didChangePrimary?(field, true)
      }
    }
  }
}
