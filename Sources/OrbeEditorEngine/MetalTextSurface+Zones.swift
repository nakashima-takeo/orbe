import AppKit
import OrbeEditorCore

/// 絵の差し込み 1 つの main の持ち物——載せる側の絵の差し込み（面が保持する）・絵を問うた幅・最後に返った絵と、それを
/// 写した描く材料と当たりの表。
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

/// ポインタの下の押せる場所。
struct HoveredButton: Equatable {
  var zone: ObjectIdentifier
  var id: AnyHashable
}

/// 絵の差し込み（絵を問い・材料に写し・幅に合わせ・描き直す）と、入力欄の場（作る・使い回す・閉じる）と、押せる場所の
/// ホバー。絵を問うのも写すのも main の取引の中で、描く材料は並びと同じ書き込みで材料の箱に載る（描画スレッドは引き
/// 取った版の並びと材料で描く）。
extension MetalTextSurface {
  /// 今の、絵の差し込みに絵を問う幅（本文の区画の幅）。
  var zoneWidth: CGFloat { surfaceLayout.text.width }

  /// 置く絵の差し込みを `list` にする（取引の中）——新しいものは今の幅で絵を問うて写し、外れたものは手放す。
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
      // 合わせた幅と違う幅で問うた絵の差し込みがあれば、取引の終わりに幅を合わせ直す。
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

  /// 絵を描く材料と当たりの表に写して書く（取引の中）。前の写しと同じ層は使い回す（→ `ZonePainter`）。入力欄の場を作り・
  /// 使い回し、描き直した絵から消えた入力欄の場は取引の終わりに閉じる。絵の差し込みの文の選択を確かめ直す。高さが変われば
  /// 取引の終わりに並びを組み直す。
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

  /// 絵の差し込み `entry` が描いていた入力欄のうち、`keeping` に無いものを、どの絵の差し込みも描いていない場にする
  /// （取引の終わりに閉じる）。
  private func orphanFields(of entry: ZoneEntry, keeping: Set<AnyHashable>) {
    let id = ObjectIdentifier(entry.zone)
    for field in entry.hits.fields where !keeping.contains(field.field.id) {
      if let site = fields[field.field.id], site.zone == id {
        site.zone = nil
        unplacedFields.insert(field.field.id)
      }
    }
  }

  /// 入力欄 `field` の場（無ければ作る）。同じ id には同じ型の参照が来る。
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

  /// 絵の差し込みを合わせ直す仕事が残っている（→ `settleZones`）。
  var zonesNeedSettling: Bool {
    zoneHeightsChanged || zonesResized || zoneImagesChanged || !unplacedFields.isEmpty
      || (!zones.isEmpty && settledZoneWidth != zoneWidth)
  }

  /// 取引の確定の最初に、絵の差し込みを今に合わせる（取引の中）——絵を問う幅（本文の区画の幅）が前に合わせた幅から
  /// 変わっていれば、その幅の絵を問い直し、どの絵の差し込みも描いていない入力欄の場を閉じ（主なら本文が主になる）、高さが
  /// 変わった絵の差し込みで並びを組み直す（閉じた場の知らせの中で描き直した高さも同じ取引に入る）。絵の差し込みを置いたか、
  /// 外したか、高さが変わったなら、相手の面の空きを揃え（相手の取引も同じ確定に入り、2 面は一緒に出す
  /// ので同じコマに揃う）、写した材料の画像が前から変わったか画像を持つ材料を外したなら、どの材料も指さない画像の覚えを
  /// 手放す。どれも、幅が変わらず、描き直した絵の高さと画像が変わらない取引（スクロール・打鍵・ホバー）では、置いている
  /// 絵の差し込みと入力欄の数に比例する仕事をしない。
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

  /// どの絵の差し込み・帯・操作ガターも指さない画像の覚えを手放す。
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

  /// 載せる側が描いた絵の高さで並びの高さを置き直す（差し込んだ行の列と折り返しは引き継ぎ、見えている先頭の行は確定で保つ）。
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

  /// 取引の中で並びが変わる（取引の前の並びを、見えている先頭の行を保つ起点として覚える）。
  func noteRowsChange() {
    if transaction?.anchor == nil { transaction?.anchor = rows }
  }

  /// 外観・色空間・倍率が変わった——絵の差し込みの色と画像を写し直し（絵は問い直さない）、入力欄の色を解き直す。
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

  // MARK: - 入力欄（契約）

  func replaceText(of field: ZoneTextField, with text: String) {
    let site = fieldSite(for: field)
    site.editor.replaceAll(with: text)
  }

  func focus(_ field: ZoneTextField) {
    _ = fieldSite(for: field)
    setPrimary(.field(field.id))
  }

  // MARK: - 押せる場所のホバー

  /// ポインタ（面の座標。面の外なら nil）の下へ、行の頭の印と、帯と押せる場所のホバーを移し、押せる場所の出入りを
  /// 載せる側へ知らせる。移す間に起きた確定はポインタを引き直さない（今のポインタで引いている最中なので）。
  func hover(at point: CGPoint?) {
    guard !hovering else { return }
    hovering = true
    defer { hovering = false }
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

  /// ポインタの位置でホバーやカーソル形が変わる要素を持っている、またはホバー中か。
  var hasInteractivePointerTargets: Bool {
    rows.hasZones || hoveredButton != nil || showsLeadingMarks || leadingMarkHover != nil
      || rows.hasBands || foldBandHover != nil || rows.hasRowBands
      || presentation.actionGutter != nil || gutterButtonHover != nil
      || rows.hasNumberSelect || numberSelectHover != nil
      || (stack?.layout.divider.highlight != nil && stack?.pointer != nil)
  }

  /// 窓の今のポインタの位置でホバーとポインタの形を引き直す（スクロール・並び・載せる側が描いた絵が変わり、押せる場所が
  /// ポインタの下を動いた）。引き直しを実行したら true を返す。
  @discardableResult
  func refreshPointer(force: Bool = false) -> Bool {
    guard !hovering else { return false }
    guard force || hasInteractivePointerTargets else { return false }
    guard let view = place?.viewIfLoaded else { return false }
    view.refreshPointer()
    return true
  }
}
