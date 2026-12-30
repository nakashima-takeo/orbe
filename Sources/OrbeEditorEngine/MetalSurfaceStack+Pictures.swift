import AppKit
import OrbeEditorCore

extension MetalSurfaceStack {
  func paint(_ entry: ZoneEntry) {
    let previous = entry.hits
    let painted = painter.paint(
      entry.picture, ZonePainter.Look(appearance: place.appearance, space: space, scale: scale),
      reusing: (entry.material, entry.hits),
      serial: { _ in preconditionFailure("並びが描く絵に入力欄は置けない") })
    entry.material = painted.material
    entry.hits = painted.hits
    validateTextSelection(entry, previous: previous)
  }

  @discardableResult
  private func repaint(_ entry: ZoneEntry, width: CGFloat) -> Bool {
    let height = entry.picture.height
    entry.width = width
    entry.picture = entry.zone.picture(width: width)
    paint(entry)
    guard entry.picture.height != height else { return false }
    sectionsRevision += 1
    return true
  }

  func redrawZone(_ zone: SurfaceZone) {
    guard let index = indexByZone[ObjectIdentifier(zone)] else { return }
    let entry: ZoneEntry
    let isPicture: Bool
    if case .picture(let picture) = sections[index].body, picture.zone === zone {
      (entry, isPicture) = (picture, true)
    } else if let header = headers[index] {
      (entry, isPicture) = (header, false)
    } else {
      return
    }
    let previous = entry.hits
    let resized = repaint(entry, width: entry.width)
    if resized, isPicture {
      unmeasured?.insert(index)
      unplaced?.insert(index)
    }
    keepImages()
    invalidate()
    if resized || !entry.hits.hasSameTargets(as: previous) { place.refreshPointerNow() }
  }

  func widthDidChange() {
    for index in pictureIndices {
      guard case .picture(let entry) = sections[index].body else { continue }
      if repaint(entry, width: size.width) { unplaced?.insert(index) }
      unmeasured?.insert(index)
    }
    for entry in headers.values { repaint(entry, width: size.width) }
    keepImages()
  }

  func appearanceDidChange() {
    palette = nil
    for entry in pictureEntries { paint(entry) }
    for entry in headers.values { paint(entry) }
    keepImages()
    invalidate()
  }

  private func keepImages() {
    var keys = Set(headers.values.flatMap(\.material.pixelKeys))
    for entry in pictureEntries { keys.formUnion(entry.material.pixelKeys) }
    painter.keep(images: keys)
  }

  private var pictureEntries: [ZoneEntry] {
    pictureIndices.compactMap { index in
      if case .picture(let entry) = sections[index].body { entry } else { nil }
    }
  }

  @discardableResult
  func paintHeaders(at y: Double) -> Bool {
    let range = ranges(at: y).nearby
    var changed = false
    for index in range {
      guard let header = sections[index].header, headers[index] == nil else { continue }
      let entry = ZoneEntry(
        zone: header.zone, width: size.width, picture: header.zone.picture(width: size.width))
      paint(entry)
      drawHeader(entry, at: index)
      changed = true
    }
    let leaving = headers.keys.filter { !range.contains($0) }
    for index in leaving { eraseHeader(at: index) }
    guard changed || !leaving.isEmpty else { return false }
    if !leaving.isEmpty {
      dropTextSelectionIfRemoved()
      keepImages()
    }
    isDirty = true
    return true
  }

  func headerMaterials() -> [Int: ZoneMaterial] {
    headers.mapValues(\.material)
  }

  func pictureMaterials() -> [Int: ZoneMaterial] {
    var materials: [Int: ZoneMaterial] = [:]
    for index in pictureIndices {
      if case .picture(let entry) = sections[index].body { materials[index] = entry.material }
    }
    return materials
  }

  func ranges(at y: Double) -> (visible: Range<Int>, nearby: Range<Int>) {
    let height = Double(size.height)
    let margin = Double(layout.nearbyScreens) * height
    let geometry = geometry
    return (
      geometry.sections(from: y, to: y + height),
      geometry.sections(from: y - margin, to: y + height + margin)
    )
  }

  var visibleSections: [AnyHashable] {
    ranges(at: shownPosition.y).visible.map { sectionIDs[$0].id }
  }

  var nearbySections: [AnyHashable] {
    ranges(at: shownPosition.y).nearby.map { sectionIDs[$0].id }
  }

  func refreshSections(at y: Double) {
    paintHeaders(at: y)
    if isDirty { place.flushLater() }
    let (visible, nearby) = ranges(at: y)
    let previous = announced
    if previous.list == listRevision, previous.visible == visible, previous.nearby == nearby {
      return
    }
    let next = AnnouncedSections(
      list: listRevision, visible: visible, nearby: nearby,
      visibleIDs: visible.map { sectionIDs[$0].id }, nearbyIDs: nearby.map { sectionIDs[$0].id })
    announced = next
    if previous.visibleIDs == next.visibleIDs, previous.nearbyIDs == next.nearbyIDs { return }
    delegate?.stackDidChangeSections(self)
  }

  func scroll(toSection id: AnyHashable, motion: ScrollMotion) {
    let id = StackSectionID(id)
    guard indexByID[id] != nil else { return }
    placeDestination(
      ScrollDestination(
        x: shownPosition.x, id: id, offset: 0, glide: place.resolveGlide(motion), anchor: .top))
  }
}

struct AnnouncedSections {
  var list = 0
  var visible = 0..<0
  var nearby = 0..<0
  var visibleIDs: [AnyHashable] = []
  var nearbyIDs: [AnyHashable] = []
}
