import AppKit
import OrbeEditorCore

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

  func drawHeader(_ entry: ZoneEntry, at index: Int) {
    headers[index] = entry
    indexByZone[ObjectIdentifier(entry.zone)] = index
  }

  func eraseHeader(at index: Int) {
    guard let entry = headers.removeValue(forKey: index) else { return }
    forget(entry.zone, at: index)
  }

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

  private func carriedSections(into next: [StackSectionID: Int]) -> [(at: Int, previous: Int)] {
    var carried: [(at: Int, previous: Int)] = []
    for index in sections.indices
    where sections[index].holdsContent || sections[index].remembered != nil {
      if let at = next[sectionIDs[index]] { carried.append((at, index)) }
    }
    return carried.sorted { $0.at < $1.at }
  }

  private var contentIndices: [Int] {
    pictureIndices.union(indexBySurface.values).sorted()
  }

  private func sectionsDidChange() {
    pruneStaleRevealedAnchors()
    dropTextSelectionIfRemoved()
    sectionsRevision += 1
    invalidate()
  }

  private func state(of sections: [Section]) -> (
    surfaces: Set<ObjectIdentifier>, pairs: Set<StackPairKey>
  ) {
    (
      Set(sections.flatMap(\.surfaces).map(ObjectIdentifier.init)),
      Set(sections.compactMap(\.pairKey))
    )
  }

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

  private static func fitsDocument(_ list: [StackSection]) -> Bool {
    guard let section = list.first else { return true }
    guard list.count == 1, section.header == nil, case .surface = section.body else { return false }
    return true
  }

  private func matches(_ list: [StackSection]) -> Bool {
    list.count == sections.count
      && list.indices.allSatisfy {
        list[$0].id == sectionIDs[$0].id && Self.matches(list[$0], sections[$0])
      }
  }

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

  private func register(_ section: Section, at index: Int) {
    for surface in section.surfaces { indexBySurface[ObjectIdentifier(surface)] = index }
    guard case .picture(let entry) = section.body else { return }
    indexByZone[ObjectIdentifier(entry.zone)] = index
    pictureIndices.insert(index)
  }

  private func unregister(_ section: Section, at index: Int) {
    for surface in section.surfaces { indexBySurface[ObjectIdentifier(surface)] = nil }
    if case .picture(let entry) = section.body { forget(entry.zone, at: index) }
    pictureIndices.remove(index)
  }

  private func forget(_ zone: SurfaceZone, at index: Int) {
    let id = ObjectIdentifier(zone)
    if indexByZone[id] == index { indexByZone[id] = nil }
  }

  private func remount() {
    mounted = Set(indexBySurface.values).sorted().flatMap { sections[$0].surfaces }
  }
}

extension MetalSurfaceStack.Section {
  init(_ section: StackSection, body: MetalSurfaceStack.Body, remembered: Double?, inset: Double) {
    let header = section.header.map {
      MetalSurfaceStack.Header(zone: $0.zone, height: Double(max(0, $0.height)), shadow: $0.shadow)
    }
    self.init(header: header, body: body, band: header?.height ?? inset, remembered: remembered)
  }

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

struct StackPairKey: Hashable {
  let left: ObjectIdentifier
  let right: ObjectIdentifier
}

struct StackSplit {
  let left: CGFloat
  let right: CGFloat
  let rightWidth: CGFloat

  var center: CGFloat { (left + right) / 2 }

  func reach(hitWidth: CGFloat) -> CGFloat { max(hitWidth, right - left) / 2 }
}
