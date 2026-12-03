import AppKit
import OrbeEditorCore

/// 並びが描く絵（見出しと絵だけの区画）と、見えている区画・近くの区画。絵だけの区画の絵は置いたときに並びの幅で問い
/// （高さが要る）、見出しの絵は近くの区画の分だけ問う（高さは載せる側が添えている）。どちらも幅が変わったら問い直し、外観が
/// 変わったら写し直す。
extension MetalSurfaceStack {
  /// 絵を描く材料と当たりの表に写す（前の写しと同じ層は使い回す→ `ZonePainter`）。
  func paint(_ entry: ZoneEntry) {
    let painted = painter.paint(
      entry.picture, ZonePainter.Look(appearance: place.appearance, space: space, scale: scale),
      reusing: (entry.material, entry.hits),
      serial: { _ in preconditionFailure("並びが描く絵に入力欄は置けない") })
    precondition(
      painted.hits.layers.allSatisfy { $0.hits.texts.isEmpty }, "並びが描く絵に選べる文は置けない")
    entry.material = painted.material
    entry.hits = painted.hits
  }

  /// 絵 `entry` を幅 `width` で問い直して写す。高さが変われば区画の上端を出し直す。
  private func repaint(_ entry: ZoneEntry, width: CGFloat) {
    let height = entry.picture.height
    entry.width = width
    entry.picture = entry.zone.picture(width: width)
    paint(entry)
    if entry.picture.height != height { sectionsRevision += 1 }
  }

  func redrawZone(_ zone: SurfaceZone) {
    guard let index = indexByZone[ObjectIdentifier(zone)] else { return }
    let section = sections[index]
    if case .picture(let entry) = section.body, entry.zone === zone {
      repaint(entry, width: entry.width)
      unmeasured?.insert(index)
      listDirty = true
    } else if let entry = headers[index] {
      repaint(entry, width: entry.width)
    } else {
      return
    }
    keepImages()
    invalidate()
  }

  /// 並びの幅が変わった——絵だけの区画と、描いている見出しの絵を問い直す。
  func widthDidChange() {
    for index in pictureIndices {
      guard case .picture(let entry) = sections[index].body else { continue }
      repaint(entry, width: size.width)
      unmeasured?.insert(index)
    }
    for entry in headers.values { repaint(entry, width: size.width) }
    keepImages()
  }

  /// 外観・色空間・倍率が変わった——絵の色と画像を写し直す（絵は問い直さない）。
  func appearanceDidChange() {
    for entry in pictureEntries { paint(entry) }
    for entry in headers.values { paint(entry) }
    keepImages()
    invalidate()
  }

  /// どの絵の材料も指さない画像の覚えを手放す。
  private func keepImages() {
    var keys = Set(headers.values.flatMap(\.material.pixelKeys))
    for entry in pictureEntries { keys.formUnion(entry.material.pixelKeys) }
    painter.keep(images: keys)
  }

  /// 絵だけの区画の絵。
  private var pictureEntries: [ZoneEntry] {
    pictureIndices.compactMap { index in
      if case .picture(let entry) = sections[index].body { entry } else { nil }
    }
  }

  /// 近くの区画の見出しの絵を問い（まだ問うていないものだけ）、近くの区画の外の見出しの絵を手放す。問うたか手放した見出しがあれば、置き場の材料へ書く。
  func paintHeaders(at y: Double) {
    let range = ranges(at: y).nearby
    var changed = false
    for index in range {
      guard let header = sections[index].header, headers[index] == nil else { continue }
      let entry = ZoneEntry(
        zone: header.zone, width: size.width, picture: header.zone.picture(width: size.width))
      paint(entry)
      headers[index] = entry
      changed = true
    }
    let count = headers.count
    headers = headers.filter { range.contains($0.key) }
    guard changed || headers.count != count else { return }
    if headers.count != count { keepImages() }
    isDirty = true
  }

  /// 描いている見出しの絵の材料（区画の番号で引く）。
  func headerMaterials() -> [Int: ZoneMaterial] {
    headers.mapValues(\.material)
  }

  /// 絵だけの区画の絵の材料（区画の番号で引く）。
  func pictureMaterials() -> [Int: ZoneMaterial] {
    var materials: [Int: ZoneMaterial] = [:]
    for index in pictureIndices {
      if case .picture(let entry) = sections[index].body { materials[index] = entry.material }
    }
    return materials
  }

  // MARK: - 見えている区画

  /// 位置 `y` で見えている区画と、近くの区画。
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
    ranges(at: shownPosition.y).visible.map { sections[$0].id }
  }

  var nearbySections: [AnyHashable] {
    ranges(at: shownPosition.y).nearby.map { sections[$0].id }
  }

  /// 今の位置で、近くの区画の見出しの絵を問い、見えている区画か近くの区画が変わっていれば載せる側へ知らせる。
  func refreshSections() {
    let y = shownPosition.y
    paintHeaders(at: y)
    if isDirty { place.flushLater() }
    let (visible, nearby) = ranges(at: y)
    let previous = announced
    if previous.list == listRevision, previous.visible == visible, previous.nearby == nearby {
      return
    }
    let next = AnnouncedSections(
      list: listRevision, visible: visible, nearby: nearby,
      visibleIDs: visible.map { sections[$0].id }, nearbyIDs: nearby.map { sections[$0].id })
    announced = next
    if previous.visibleIDs == next.visibleIDs, previous.nearbyIDs == next.nearbyIDs {
      return
    }
    delegate?.stackDidChangeSections(self)
  }

  func scroll(toSection id: AnyHashable) {
    guard let index = indexByID[id] else { return }
    pendingPosition = SIMD2(shownPosition.x, geometry.top(index))
    place.flushLater()
  }
}

/// 最後に知らせた、見えている区画と近くの区画——区画の列の版と番号の範囲と id（列が同じ間は範囲で、丸ごと置いた後は id で
/// 比べる）。
struct AnnouncedSections {
  var list = 0
  var visible = 0..<0
  var nearby = 0..<0
  var visibleIDs: [AnyHashable] = []
  var nearbyIDs: [AnyHashable] = []
}
