import AppKit
import OrbeEditorCore

/// 区画の列と配置を置く——列を丸ごと置くか、列の中の区画を id で置き直し、外れた面を戻し、載った面を移し、左右の面の対を
/// 結ぶ。区画を置き直す仕事は、置き直す区画の数に比例し、列の長さに依らない。列を丸ごと置く仕事は、新しい列の区画ごとに
/// id のハッシュを 1 回求めて表に入れることに比例し、前の列から引き継ぐもの（絵・中身を持っていたときの最後の高さ・載って
/// いる面・描いている見出し）は、それらを持つ区画とだけ照らす。
extension MetalSurfaceStack {
  func setSections(_ list: [StackSection], layout: StackLayout) {
    guard !isClosed else { return }
    precondition(overview == .thumbs || Self.fitsDocument(list), "文書の形の区画の列は、見出しの無い面 1 枚の区画 1 つか空")
    guard layout != self.layout || !matches(list) else { return }
    let old = contentIndices.map { sections[$0] }
    let before = state(of: old)
    var keys: [StackSectionID] = []
    keys.reserveCapacity(list.count)
    var nextIndexByID: [StackSectionID: Int] = [:]
    nextIndexByID.reserveCapacity(list.count)
    for index in list.indices {
      let key = StackSectionID(list[index].id)
      precondition(nextIndexByID.updateValue(index, forKey: key) == nil, "区画の id は列の中で一意")
      keys.append(key)
    }
    let carried = carriedSections(into: nextIndexByID)
    var next: [Section] = []
    next.reserveCapacity(list.count)
    var holding: [Int] = []
    var cursor = carried.startIndex
    for index in list.indices {
      var previous: Int?
      if cursor < carried.endIndex, carried[cursor].at == index {
        previous = carried[cursor].previous
        cursor += 1
      }
      let section = section(list[index], replacing: previous)
      if section.holdsContent { holding.append(index) }
      next.append(section)
    }
    release(old, keeping: state(of: holding.map { next[$0] }))
    var drawn: [Int: ZoneEntry] = [:]
    for (index, entry) in headers {
      guard let at = nextIndexByID[sectionIDs[index]], next[at].header?.zone === entry.zone
      else { continue }
      drawn[at] = entry
    }
    sections = next
    sectionIDs = keys
    indexByID = nextIndexByID
    self.layout = layout
    listRevision += 1
    unmeasured = nil
    unplaced = nil
    indexBySurface = [:]
    indexByZone = [:]
    pictureIndices = []
    headers = [:]
    for index in holding { register(sections[index], at: index) }
    for (index, entry) in drawn { drawHeader(entry, at: index) }
    remount()
    mount(holding, addedTo: before)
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
    let old = changed.map { sections[$0.index] }
    let next = changed.map {
      section($0.section, replacing: $0.index)
    }
    let before = state(of: old)
    release(old, keeping: state(of: next))
    for (index, section) in zip(changed.map(\.index), old) { unregister(section, at: index) }
    for (index, section) in zip(changed.map(\.index), next) {
      if sections[index].header?.zone !== section.header?.zone { eraseHeader(at: index) }
      sections[index] = section
      register(section, at: index)
    }
    self.layout = layout
    unmeasured?.formUnion(changed.map(\.index))
    unplaced?.formUnion(changed.map(\.index))
    remount()
    mount(changed.map(\.index), addedTo: before)
    if relaid {
      for surface in mounted { resize(surface, force: false) }
    }
    sectionsDidChange()
  }

  /// 描いた見出しの絵 `entry` を区画 `index` の見出しとして持ち、絵から区画を引けるようにする。
  func drawHeader(_ entry: ZoneEntry, at index: Int) {
    headers[index] = entry
    indexByZone[ObjectIdentifier(entry.zone)] = index
  }

  /// 区画 `index` の見出しの絵を手放す（描いていなければ何もしない）。
  func eraseHeader(at index: Int) {
    guard let entry = headers.removeValue(forKey: index) else { return }
    forget(entry.zone, at: index)
  }

  /// 置き直す区画 `list` のうち、今と違う区画と、その番号。
  private func changes(in list: [StackSection]) -> [(index: Int, section: StackSection)] {
    var changed: [(index: Int, section: StackSection)] = []
    for section in list {
      guard let index = index(of: section.id) else {
        preconditionFailure("置き直す区画の id は列にある")
      }
      if !Self.matches(section, sections[index]) { changed.append((index, section)) }
    }
    precondition(Set(changed.map(\.index)).count == changed.count, "置き直す区画の id は重ならない")
    return changed
  }

  /// 列を丸ごと置くとき、新しい列（id から番号を引く表は `next`）の同じ id の区画へ引き継ぐものを持つ今の区画——中身（面・
  /// 左右の面・絵）か、中身を持っていたときの最後の高さを持つ区画——の番号と、新しい列での番号（新しい列の順）。ほかの区画
  /// から引き継ぐものは無い（描いている見出しは別に引き継ぐ）。
  private func carriedSections(into next: [StackSectionID: Int]) -> [(at: Int, previous: Int)] {
    var carried: [(at: Int, previous: Int)] = []
    for index in sections.indices
    where sections[index].holdsContent || sections[index].remembered != nil {
      if let at = next[sectionIDs[index]] { carried.append((at, index)) }
    }
    return carried.sorted { $0.at < $1.at }
  }

  /// 中身を持つ区画（面・左右の面・絵だけ）の番号（区画の順）。
  private var contentIndices: [Int] {
    pictureIndices.union(indexBySurface.values).sorted()
  }

  private func sectionsDidChange() {
    dropTextSelectionIfRemoved()
    sectionsRevision += 1
    invalidate()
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

  /// 外す区画 `old` の面のうち、次の区画の面と左右の面の対 `kept` に無い面を外す——キーの行き先なら行き先を無くし、
  /// 無くなる左右の面の対を解き、並びから外す（外した面は描かれない）。
  private func release(
    _ old: [Section], keeping kept: (surfaces: Set<ObjectIdentifier>, pairs: Set<StackPairKey>)
  ) {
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

  /// 区画 `item` を置いた区画。今の列に同じ id の区画 `previous` があれば、同じ絵なら問うた絵を、中身を持っていたときの
  /// 最後の高さ（空きの高さ）を引き継ぐ。
  private func section(_ item: StackSection, replacing previous: Int?) -> Section {
    let remembered = previous.flatMap {
      sections[$0].holdsContent ? bodyHeight(of: $0) : sections[$0].remembered
    }
    let body: Body
    switch item.body {
    case .none:
      body = .none
    case .picture(let zone):
      if let previous, case .picture(let entry) = sections[previous].body, entry.zone === zone {
        body = .picture(entry)
      } else {
        let width = size.width
        let entry = ZoneEntry(zone: zone, width: width, picture: zone.picture(width: width))
        paint(entry)
        body = .picture(entry)
      }
    case .surface(let surface):
      body = .surface(metal(surface))
    case .pair(let left, let right):
      body = .pair(metal(left), metal(right))
    case .space(let estimate):
      body = .space(remembered ?? Double(max(0, estimate)))
    }
    return Section(item, body: body, remembered: remembered, inset: documentInset)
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
      && list.indices.allSatisfy {
        list[$0].id == sectionIDs[$0].id && Self.matches(list[$0], sections[$0])
      }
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

  /// 区画 `index` の `section` の面と絵だけの区画の絵を、区画を引く表に入れる。
  private func register(_ section: Section, at index: Int) {
    for surface in section.surfaces { indexBySurface[ObjectIdentifier(surface)] = index }
    guard case .picture(let entry) = section.body else { return }
    indexByZone[ObjectIdentifier(entry.zone)] = index
    pictureIndices.insert(index)
  }

  /// 区画 `index` の `section` の面と絵だけの区画の絵を、区画を引く表から除く。
  private func unregister(_ section: Section, at index: Int) {
    for surface in section.surfaces { indexBySurface[ObjectIdentifier(surface)] = nil }
    if case .picture(let entry) = section.body { forget(entry.zone, at: index) }
    pictureIndices.remove(index)
  }

  /// 絵 `zone` から区画 `index` を引けないようにする（ほかの区画を指していれば残す）。
  private func forget(_ zone: SurfaceZone, at index: Int) {
    let id = ObjectIdentifier(zone)
    if indexByZone[id] == index { indexByZone[id] = nil }
  }

  /// 載っている面を、区画を引く表から区画の順に並べ直す。
  private func remount() {
    mounted = Set(indexBySurface.values).sorted().flatMap { sections[$0].surfaces }
  }
}

extension MetalSurfaceStack.Section {
  /// 並びの区画 `section`（中身は `body`、中身を持っていたときの最後の高さは `remembered`。見出しが無ければ、帯の高さは
  /// `inset`）。
  init(_ section: StackSection, body: MetalSurfaceStack.Body, remembered: Double?, inset: Double) {
    let header = section.header.map {
      MetalSurfaceStack.Header(zone: $0.zone, height: Double(max(0, $0.height)), shadow: $0.shadow)
    }
    self.init(header: header, body: body, band: header?.height ?? inset, remembered: remembered)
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
