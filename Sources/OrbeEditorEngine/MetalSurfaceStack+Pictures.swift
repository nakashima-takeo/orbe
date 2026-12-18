import AppKit
import OrbeEditorCore

/// 並びが描く絵（見出しと絵だけの区画）と、見えている区画・近くの区画。絵だけの区画の絵は置いたときに並びの幅で問い
/// （高さが要る）、見出しの絵は近くの区画の分だけ問う（高さは載せる側が添えている）。どちらも幅が変わったら問い直し、外観が
/// 変わったら写し直す。
extension MetalSurfaceStack {
  /// 絵を描く材料と当たりの表に写す（前の写しと同じ層は使い回す→ `ZonePainter`）。絵の文の選択を確かめ直す。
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

  /// 絵 `entry` を幅 `width` で問い直して写す。高さが変われば区画の上端を出し直し、true を返す。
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

  /// 絵だけの区画の絵は、高さが変わったときだけ、その区画を描画スレッドへ渡し直す（高さが同じなら、絵の材料だけを渡す）。
  /// 高さか当たりが変われば、その場でポインタを引き直す（絵の持ち主は、描き直させた処理の中でホバーの変化を受け取る）。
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

  /// 並びの幅が変わった——絵だけの区画と、描いている見出しの絵を問い直す。
  func widthDidChange() {
    for index in pictureIndices {
      guard case .picture(let entry) = sections[index].body else { continue }
      if repaint(entry, width: size.width) { unplaced?.insert(index) }
      unmeasured?.insert(index)
    }
    for entry in headers.values { repaint(entry, width: size.width) }
    keepImages()
  }

  /// 外観・色空間・倍率が変わった——絵の色と画像を写し直し（絵は問い直さない）、並びの色を解き直す。
  func appearanceDidChange() {
    palette = nil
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

  /// 近くの区画の見出しの絵を問い（まだ問うていないものだけ）、近くの区画の外の見出しの絵を手放す。問うたか手放した見出しがあれば、置き場の材料へ書き true を返す。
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
    ranges(at: shownPosition.y).visible.map { sectionIDs[$0].id }
  }

  var nearbySections: [AnyHashable] {
    ranges(at: shownPosition.y).nearby.map { sectionIDs[$0].id }
  }

  /// 位置 `y` で、近くの区画の見出しの絵を問い、見えている区画か近くの区画が変わっていれば載せる側へ知らせる。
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
    guard let index = index(of: id) else { return }
    let x = shownPosition.x
    if let glide = place.resolveGlide(motion) {
      placeGlide(PendingGlide(x: x, id: id, offset: 0, glide: glide))
    } else {
      placePosition(SIMD2(x, geometry.top(index)))
    }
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
