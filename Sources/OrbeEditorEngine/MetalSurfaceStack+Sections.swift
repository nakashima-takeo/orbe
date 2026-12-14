import AppKit
import OrbeEditorCore

/// 区画の列と配置を置く——列を丸ごと置くか、列の中の区画を id で置き直し、外れた面を戻し、載った面を移し、左右の面の対を
/// 結ぶ。区画を置き直す仕事は、置き直す区画の数に比例し、列の長さに依らない。
extension MetalSurfaceStack {
  func setSections(_ list: [StackSection], layout: StackLayout) {
    guard !isClosed else { return }
    precondition(Set(list.map(\.id)).count == list.count, "区画の id は列の中で一意")
    precondition(overview == .thumbs || Self.fitsDocument(list), "文書の形の区画の列は、見出しの無い面 1 枚の区画 1 つか空")
    guard layout != self.layout || !matches(list) else { return }
    for index in sections.indices where sections[index].holdsContent {
      lastHeights[sections[index].id] = bodyHeight(of: index)
    }
    let previous = Dictionary(uniqueKeysWithValues: sections.map { ($0.id, $0) })
    let next = list.map {
      Section($0, body: body(of: $0, previous: previous[$0.id]), inset: documentInset)
    }
    let before = state(of: sections)
    release(sections, keeping: next)
    let drawn = headers.compactMap { index, entry in
      sections[index].header?.zone === entry.zone ? (sections[index].id, entry) : nil
    }
    sections = next
    self.layout = layout
    listRevision += 1
    unmeasured = nil
    reindex()
    headers = [:]
    for (id, entry) in drawn {
      guard let index = indexByID[id], sections[index].header?.zone === entry.zone else { continue }
      headers[index] = entry
    }
    mount(sections.indices, addedTo: before)
    sectionsDidChange()
  }

  func updateSections(_ list: [StackSection], layout: StackLayout) {
    guard !isClosed else { return }
    let changed = changes(in: list)
    precondition(
      overview == .thumbs || Self.fitsDocument(changed.map(\.section)),
      "文書の形の区画の列は、見出しの無い面 1 枚の区画 1 つか空")
    let relaid = layout != self.layout
    guard !changed.isEmpty || relaid else { return }
    for (index, _) in changed where sections[index].holdsContent {
      lastHeights[sections[index].id] = bodyHeight(of: index)
    }
    let old = changed.map { sections[$0.index] }
    let next = changed.map {
      Section(
        $0.section, body: body(of: $0.section, previous: sections[$0.index]),
        inset: documentInset)
    }
    let before = state(of: old)
    release(old, keeping: next)
    for (index, section) in zip(changed.map(\.index), old) { unregister(section, at: index) }
    for (index, section) in zip(changed.map(\.index), next) {
      if sections[index].header?.zone !== section.header?.zone { headers[index] = nil }
      sections[index] = section
      register(section, at: index)
    }
    self.layout = layout
    unmeasured?.formUnion(changed.map(\.index))
    remount()
    mount(changed.map(\.index), addedTo: before)
    if relaid {
      for surface in mounted { resize(surface, force: false) }
    }
    sectionsDidChange()
  }

  /// 置き直す区画 `list` のうち、今と違う区画と、その番号。
  private func changes(in list: [StackSection]) -> [(index: Int, section: StackSection)] {
    var changed: [(index: Int, section: StackSection)] = []
    for section in list {
      guard let index = indexByID[section.id] else {
        preconditionFailure("置き直す区画の id は列にある")
      }
      if !Self.matches(section, sections[index]) { changed.append((index, section)) }
    }
    precondition(Set(changed.map(\.index)).count == changed.count, "置き直す区画の id は重ならない")
    return changed
  }

  private func sectionsDidChange() {
    dropTextSelectionIfRemoved()
    sectionsRevision += 1
    listDirty = true
    invalidate()
    place.viewIfLoaded?.refreshPointer()
  }

  /// 区画 `sections` に載っている面と、左右の面の対。
  private func state(of sections: [Section]) -> (
    surfaces: Set<ObjectIdentifier>, pairs: Set<StackPairKey>
  ) {
    (
      Set(sections.flatMap(\.surfaces).map(ObjectIdentifier.init)),
      Set(sections.compactMap(\.pairKey))
    )
  }

  /// 外す区画 `old` の面のうち、次の区画 `next` に無い面を外す——キーの行き先なら行き先を無くし、無くなる左右の面の対を
  /// 解き、並びから外す（外した面は描かれない）。
  private func release(_ old: [Section], keeping next: [Section]) {
    let kept = state(of: next)
    let leaving = old.flatMap(\.surfaces).filter { !kept.surfaces.contains(ObjectIdentifier($0)) }
    if let key, leaving.contains(where: { $0 === key }) { makeKey(nil) }
    for section in old {
      guard case .pair(let left, _) = section.body, let pair = section.pairKey,
        !kept.pairs.contains(pair)
      else { continue }
      left.unpairInStack()
    }
    for surface in leaving { surface.move(to: nil) }
  }

  /// 区画 `indices` の面を載せる——前の状態 `before` に無かった面を並びへ載せ、どの面にも幅と、置き場が渡す配置（俯瞰を
  /// 描くのは文書の形だけ。上端の帯の高さは区画の帯の高さ）を渡し、新しい左右の面の対を互いの相手にする。
  private func mount(
    _ indices: some Sequence<Int>,
    addedTo before: (surfaces: Set<ObjectIdentifier>, pairs: Set<StackPairKey>)
  ) {
    for index in indices {
      let section = sections[index]
      let paired = if case .pair = section.body { true } else { false }
      for surface in section.surfaces {
        let added = !before.surfaces.contains(ObjectIdentifier(surface))
        if added {
          surface.move(to: self)
          surface.updateFocus(false)
        }
        surface.setPlacement(
          PlacingArrangement(
            drawsOverview: overview == .document, inset: CGFloat(section.band), isPaired: paired))
        resize(surface, force: added)
      }
      guard case .pair(let left, let right) = section.body, let pair = section.pairKey,
        !before.pairs.contains(pair)
      else { continue }
      left.pairInStack(with: right)
    }
  }

  /// 区画 `section` の中身（絵は、前の同じ id の区画が同じ絵を持っていれば、問うた絵を引き継ぐ）。
  private func body(of section: StackSection, previous: Section?) -> Body {
    switch section.body {
    case .none:
      return .none
    case .picture(let zone):
      if case .picture(let entry)? = previous?.body, entry.zone === zone { return .picture(entry) }
      let width = size.width
      let entry = ZoneEntry(zone: zone, width: width, picture: zone.picture(width: width))
      paint(entry)
      return .picture(entry)
    case .surface(let surface):
      return .surface(metal(surface))
    case .pair(let left, let right):
      return .pair(metal(left), metal(right))
    case .space(let estimate):
      return .space(lastHeights[section.id] ?? Double(max(0, estimate)))
    }
  }

  private func metal(_ surface: any TextSurface) -> MetalTextSurface {
    guard let surface = surface as? MetalTextSurface else {
      preconditionFailure("並びに載せる面は、makeMetalTextSurface で作った面")
    }
    precondition(
      overview == .document || !surface.presentation.showsMinimap,
      "つまみの並びに載せる面は、ミニマップを出さない構成の面")
    return surface
  }

  /// 区画 `list` が文書の形に置けるか（見出しの無い、面 1 枚の区画が高々 1 つ）。
  private static func fitsDocument(_ list: [StackSection]) -> Bool {
    guard let section = list.first else { return true }
    guard list.count == 1, section.header == nil, case .surface = section.body else { return false }
    return true
  }

  /// 区画の列が今と同じか（同じ値の押し直しは何もしない）。
  private func matches(_ list: [StackSection]) -> Bool {
    list.count == sections.count
      && zip(list, sections).allSatisfy { new, old in new.id == old.id && Self.matches(new, old) }
  }

  /// 区画 `new` が、同じ id の区画 `old` と同じ見出しと中身を持つか。
  private static func matches(_ new: StackSection, _ old: Section) -> Bool {
    guard new.header?.zone === old.header?.zone,
      Double(new.header?.height ?? 0) == old.header?.height ?? 0,
      new.header?.shadow == old.header?.shadow
    else { return false }
    return switch (new.body, old.body) {
    case (.none, .none), (.space, .space): true
    case (.picture(let zone), .picture(let entry)): zone === entry.zone
    case (.surface(let surface), .surface(let mounted)): surface === mounted
    case (.pair(let l, let r), .pair(let left, let right)): l === left && r === right
    default: false
    }
  }

  /// 区画の列から、区画を引く表・描画スレッドへ渡す列・載っている面を作り直す。
  private func reindex() {
    indexByID = Dictionary(uniqueKeysWithValues: sections.enumerated().map { ($1.id, $0) })
    indexBySurface = [:]
    indexByZone = [:]
    pictureIndices = []
    placeList = sections.map(\.place)
    for (index, section) in sections.enumerated() { register(section, at: index) }
    remount()
  }

  /// 区画 `index` の `section` を、区画を引く表と描画スレッドへ渡す列に入れる。
  private func register(_ section: Section, at index: Int) {
    for surface in section.surfaces { indexBySurface[ObjectIdentifier(surface)] = index }
    for zone in section.zones { indexByZone[ObjectIdentifier(zone)] = index }
    if case .picture = section.body { pictureIndices.insert(index) }
    placeList[index] = section.place
  }

  /// 区画 `index` の `section` を、区画を引く表から除く。
  private func unregister(_ section: Section, at index: Int) {
    for surface in section.surfaces { indexBySurface[ObjectIdentifier(surface)] = nil }
    for zone in section.zones { indexByZone[ObjectIdentifier(zone)] = nil }
    pictureIndices.remove(index)
  }

  /// 載っている面を、区画を引く表から区画の順に並べ直す。
  private func remount() {
    mounted = Set(indexBySurface.values).sorted().flatMap { sections[$0].surfaces }
  }
}

extension MetalSurfaceStack.Section {
  /// 並びの区画 `section`（中身は `body`。見出しが無ければ、帯の高さは `inset`）。
  init(_ section: StackSection, body: MetalSurfaceStack.Body, inset: Double) {
    let header = section.header.map {
      MetalSurfaceStack.Header(zone: $0.zone, height: Double(max(0, $0.height)), shadow: $0.shadow)
    }
    self.init(id: section.id, header: header, body: body, band: header?.height ?? inset)
  }

  /// 見出しと、絵だけの区画の絵。
  @MainActor var zones: [SurfaceZone] {
    var zones = header.map { [$0.zone] } ?? []
    if case .picture(let entry) = body { zones.append(entry.zone) }
    return zones
  }

  /// 描画スレッドへ渡す区画。
  @MainActor var place: PlaceSection {
    let body: PlaceSection.Body =
      switch body {
      case .none: .none
      case .picture(let entry): .picture(Double(max(0, entry.picture.height)))
      case .surface(let surface): .surface(surface.id)
      case .pair(let left, let right): .pair(left.id, right.id)
      case .space(let height): .space(height)
      }
    return PlaceSection(band: band, header: header?.shadow, body: body)
  }
}

/// 左右の面の組（同一性で比べる）。
struct StackPairKey: Hashable {
  let left: ObjectIdentifier
  let right: ObjectIdentifier
}

/// 左右の面の区画の、左の面の幅と、右の面の左端と幅（pt）。
struct StackSplit {
  let left: CGFloat
  let right: CGFloat
  let rightWidth: CGFloat

  /// 境の線の中央。
  var center: CGFloat { (left + right) / 2 }

  /// 当たりの幅 `hitWidth` の境の当たりの、線の中央から左右への広がり（線より狭くはしない）。
  func reach(hitWidth: CGFloat) -> CGFloat { max(hitWidth, right - left) / 2 }
}
