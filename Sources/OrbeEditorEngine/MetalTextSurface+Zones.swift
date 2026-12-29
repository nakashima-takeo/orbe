import AppKit
import OrbeEditorCore

@MainActor
final class ZoneEntry {
  let zone: SurfaceZone
  var width: CGFloat
  var picture: ZonePicture
  var material = ZoneMaterial()
  var hits = ZoneHits()

  init(zone: SurfaceZone, width: CGFloat, picture: ZonePicture) {
    self.zone = zone
    self.width = width
    self.picture = picture
  }
}

struct HoveredButton: Equatable {
  var zone: ObjectIdentifier
  var id: AnyHashable
}

extension MetalTextSurface {
  var zoneWidth: CGFloat { surfaceLayout.text.width }

  func syncZones(_ list: [SurfaceZone]) {
    let ids = Set(list.map(ObjectIdentifier.init))
    for (id, entry) in zones where !ids.contains(id) {
      zones[id] = nil
      zonesResized = true
      if !entry.material.pixelKeys.isEmpty { zoneImagesChanged = true }
      orphanFields(of: entry, keeping: [])
      transaction?.writes.append { $0.zones[id] = nil }
      if case .zoneText = primary, zoneSelection?.zone == id { setPrimary(.body) }
      if hoveredButton?.zone == id { hoveredButton = nil }
    }
    let width = zoneWidth
    for zone in list where zones[ObjectIdentifier(zone)] == nil {
      if width != settledZoneWidth { settledZoneWidth = nil }
      let entry = ZoneEntry(zone: zone, width: width, picture: zone.picture(width: width))
      zones[ObjectIdentifier(zone)] = entry
      zonesResized = true
      paint(entry)
    }
  }

  func redrawZone(_ zone: SurfaceZone) {
    guard let entry = zones[ObjectIdentifier(zone)] else { return }
    transact {
      entry.picture = zone.picture(width: entry.width)
      paint(entry)
    }
  }

  func paint(_ entry: ZoneEntry) {
    let id = ObjectIdentifier(entry.zone)
    let previous = entry.hits
    let painted = painter.paint(
      entry.picture,
      ZonePainter.Look(appearance: appearance, space: space, scale: scale),
      reusing: (entry.material, entry.hits), serial: { fieldSite(for: $0).serial })
    let fields = painted.hits.fields
    precondition(
      Set(fields.map(\.field.id)).count == fields.count, "入力欄の id は絵の差し込みの中で一意")
    orphanFields(of: entry, keeping: Set(fields.map(\.field.id)))
    if painted.imagesChanged { zoneImagesChanged = true }
    if !painted.hits.hasSameTargets(as: previous) { pointerTargets += 1 }
    entry.material = painted.material
    entry.hits = painted.hits
    for field in fields {
      guard let site = self.fields[field.field.id] else { continue }
      precondition(site.zone == nil || site.zone == id, "入力欄の id は面の中で一意（2 つの絵の差し込みに置かない）")
      site.zone = id
      site.frame = field.frame
      site.touch()
    }
    let material = entry.material
    transaction?.writes.append { $0.zones[id] = material }
    if let block = rows.block(ofZone: id),
      rows.heights[block] != Double(max(0, entry.picture.height))
    {
      zoneHeightsChanged = true
      zonesResized = true
    }
    if zoneSelection?.zone == id { validateZoneSelection(entry, previous: previous) }
  }

  private func orphanFields(of entry: ZoneEntry, keeping: Set<AnyHashable>) {
    let id = ObjectIdentifier(entry.zone)
    for field in entry.hits.fields where !keeping.contains(field.field.id) {
      if let site = fields[field.field.id], site.zone == id {
        site.zone = nil
        unplacedFields.insert(field.field.id)
      }
    }
  }

  func fieldSite(for field: ZoneTextField) -> EditingSite {
    if let site = fields[field.id] {
      precondition(site.field === field, "同じ id の入力欄には、同じ ZoneTextField を渡す")
      return site
    }
    nextFieldSerial += 1
    let site = EditingSite(surface: self, field: field, serial: nextFieldSerial)
    fields[field.id] = site
    unplacedFields.insert(field.id)
    return site
  }

  var zonesNeedSettling: Bool {
    zoneHeightsChanged || zonesResized || zoneImagesChanged || !unplacedFields.isEmpty
      || (!zones.isEmpty && settledZoneWidth != zoneWidth)
  }

  func settleZones() {
    guard zonesNeedSettling else { return }
    let width = zoneWidth
    if settledZoneWidth != width {
      settledZoneWidth = width
      for entry in zones.values where entry.width != width {
        entry.width = width
        entry.picture = entry.zone.picture(width: width)
        paint(entry)
      }
    }
    while let id = unplacedFields.popFirst() {
      guard let site = fields[id], site.zone == nil else { continue }
      if primary == .field(id) { setPrimary(.body) }
      site.editor.finishComposition(.commit)
      fields[id] = nil
      let serial = site.serial
      transaction?.writes.append { $0.fields[serial] = nil }
    }
    if zoneHeightsChanged { applyZoneHeights() }
    if zonesResized {
      zonesResized = false
      partner?.settleGaps()
    }
    if zoneImagesChanged { pruneZoneImages() }
  }

  private func pruneZoneImages() {
    zoneImagesChanged = false
    let marks = [leadingMarkLook].compactMap { $0 }
    var keys = Set((zones.values.map(\.material) + marks).flatMap(\.pixelKeys))
    if let icon = foldBandIcons?.normal { keys.insert(icon.key) }
    if let icon = foldBandIcons?.hover { keys.insert(icon.key) }
    for icon in rowBandIcons.compactMap({ $0 }) { keys.insert(icon.key) }
    for iconSet in gutterButtonIcons {
      if let icon = iconSet.normal { keys.insert(icon.key) }
      if let icon = iconSet.hover { keys.insert(icon.key) }
    }
    painter.keep(images: keys)
  }

  private func applyZoneHeights() {
    zoneHeightsChanged = false
    var changed: [Int: Double] = [:]
    for (index, content) in rows.contents.enumerated() {
      guard case .zone(let id) = content, let entry = zones[id] else { continue }
      let height = Double(max(0, entry.picture.height))
      if height != rows.heights[index] { changed[index] = height }
    }
    guard !changed.isEmpty else { return }
    noteRowsChange()
    rows.setHeights(changed)
  }

  func noteRowsChange() {
    if transaction?.anchor == nil { transaction?.anchor = rows }
  }

  func zonesAppearanceDidChange() {
    guard !zones.isEmpty || !fields.isEmpty else { return }
    transact {
      for entry in zones.values { paint(entry) }
      for site in fields.values {
        site.palette = nil
        site.touch()
      }
    }
  }

  func replaceText(of field: ZoneTextField, with text: String) {
    let site = fieldSite(for: field)
    site.editor.replaceAll(with: text)
  }

  func focus(_ field: ZoneTextField) {
    _ = fieldSite(for: field)
    if let stack, stack.keySurfaceIfMounted !== self { stack.makeKey(self) }
    setPrimary(.field(field.id))
  }

  func hover(at point: CGPoint?) {
    hoverLeadingMark(at: point)
    hoverNumberSelect(at: point)
    let found = point.map(target(at:))
    var band: Int?
    if case .foldBand(let index) = found { band = index }
    hoverFoldBand(band)
    var gutterButton: Int?
    if case .gutterButton(let id) = found { gutterButton = id }
    hoverGutterButton(gutterButton)
    var next: HoveredButton?
    if case .button(let entry, let button) = found {
      next = HoveredButton(zone: ObjectIdentifier(entry.zone), id: button.id)
    }
    guard next != hoveredButton else { return }
    let previous = hoveredButton
    hoveredButton = next
    if let previous { zones[previous.zone]?.zone.zone(.exited(previous.id)) }
    if let next { zones[next.zone]?.zone.zone(.entered(next.id)) }
  }

  var hasInteractivePointerTargets: Bool {
    rows.hasZones || hoveredButton != nil || linkPointer != nil || showsLeadingMarks
      || leadingMarkHover != nil || rows.hasBands || foldBandHover != nil || rows.hasRowBands
      || presentation.actionGutter != nil || gutterButtonHover != nil
      || rows.hasNumberSelect || numberSelectHover != nil
      || (stack?.layout.divider.highlight != nil && stack?.pointer != nil)
  }
}
