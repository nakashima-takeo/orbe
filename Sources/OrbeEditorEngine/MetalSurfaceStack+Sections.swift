import AppKit
import OrbeEditorCore

/// 区画の列と配置を置く——新旧の列を id で突き合わせ、外れた面を戻し、載った面を移し、左右の面の対を結ぶ。
extension MetalSurfaceStack {
  func setSections(_ list: [StackSection], layout: StackLayout) {
    guard !isClosed else { return }
    precondition(Set(list.map(\.id)).count == list.count, "区画の id は列の中で一意")
    guard !matches(list, layout) else { return }
    for (index, section) in sections.enumerated() where section.holdsContent {
      lastHeights[section.id] = bodyHeight(of: index)
    }
    let previous = Dictionary(uniqueKeysWithValues: sections.map { ($0.id, $0) })
    let next = list.map { section in
      Section(
        id: section.id,
        header: section.header.map {
          Header(zone: $0.zone, height: Double(max(0, $0.height)), shadow: $0.shadow)
        },
        body: body(of: section, previous: previous[section.id]))
    }
    let before = (
      surfaces: Set(mounted.map(ObjectIdentifier.init)), pairs: Set(sections.compactMap(\.pairKey))
    )
    release(keeping: next)
    sections = next
    self.layout = layout
    mounted = next.flatMap(\.surfaces)
    reindex()
    sectionsRevision += 1
    headers = headers.filter { id, entry in
      indexByID[id].flatMap { next[$0].header }.map { $0.zone === entry.zone } ?? false
    }
    mount(addedTo: before)
    listDirty = true
    invalidate()
  }

  /// 次の列 `next` に無い面を外す——キーの行き先なら行き先を無くし、無くなる左右の面の対を解き、面自身の置き場へ戻す。
  private func release(keeping next: [Section]) {
    let kept = Set(next.flatMap(\.surfaces).map(ObjectIdentifier.init))
    let pairs = Set(next.compactMap(\.pairKey))
    if let key, !kept.contains(ObjectIdentifier(key)) { makeKey(nil) }
    for section in sections {
      guard case .pair(let left, _) = section.body, let pair = section.pairKey,
        !pairs.contains(pair)
      else { continue }
      left.unpairInStack()
    }
    for surface in mounted where !kept.contains(ObjectIdentifier(surface)) {
      surface.move(to: nil)
    }
  }

  /// 今の列の面を載せる——前の列 `before` に無かった面を並びへ移し、どの面にも幅と上端の余白（見出しの高さ）を渡し、
  /// 新しい左右の面の対を互いの相手にする。
  private func mount(addedTo before: (surfaces: Set<ObjectIdentifier>, pairs: Set<StackPairKey>)) {
    for section in sections {
      for surface in section.surfaces {
        let added = !before.surfaces.contains(ObjectIdentifier(surface))
        if added {
          surface.move(to: place)
          surface.updateFocus(false)
        }
        resize(surface, force: added)
        surface.setStackInset(CGFloat(section.header?.height ?? 0))
      }
      guard case .pair(let left, let right) = section.body, let pair = section.pairKey,
        !before.pairs.contains(pair)
      else { continue }
      left.pairInStack(with: right)
    }
  }

  /// 区画 `section` の中身（絵は、前の列の同じ id の区画が同じ絵を持っていれば、問うた絵を引き継ぐ）。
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
      return .surface(Self.metal(surface))
    case .pair(let left, let right):
      return .pair(Self.metal(left), Self.metal(right))
    case .space(let estimate):
      return .space(lastHeights[section.id] ?? Double(max(0, estimate)))
    }
  }

  private static func metal(_ surface: any TextSurface) -> MetalTextSurface {
    guard let surface = surface as? MetalTextSurface else {
      preconditionFailure("並びに載せる面は、makeMetalTextSurface で作った面")
    }
    precondition(!surface.presentation.showsMinimap, "並びに載せる面は、ミニマップを出さない構成の面")
    return surface
  }

  /// 区画の列と配置が今と同じか（同じ値の押し直しは何もしない）。
  private func matches(_ list: [StackSection], _ layout: StackLayout) -> Bool {
    guard layout == self.layout, list.count == sections.count else { return false }
    for (new, old) in zip(list, sections) {
      guard new.id == old.id, new.header?.zone === old.header?.zone,
        Double(new.header?.height ?? 0) == old.header?.height ?? 0,
        new.header?.shadow == old.header?.shadow
      else { return false }
      switch (new.body, old.body) {
      case (.none, .none): continue
      case (.picture(let zone), .picture(let entry)) where zone === entry.zone: continue
      case (.surface(let surface), .surface(let mounted)) where surface === mounted: continue
      case (.pair(let l, let r), .pair(let left, let right)) where l === left && r === right:
        continue
      case (.space, .space): continue
      default: return false
      }
    }
    return true
  }

  private func reindex() {
    indexByID = Dictionary(uniqueKeysWithValues: sections.enumerated().map { ($1.id, $0) })
    indexBySurface = [:]
    indexByZone = [:]
    for (index, section) in sections.enumerated() {
      for surface in section.surfaces { indexBySurface[ObjectIdentifier(surface)] = index }
      if let header = section.header { indexByZone[ObjectIdentifier(header.zone)] = index }
      if case .picture(let entry) = section.body {
        indexByZone[ObjectIdentifier(entry.zone)] = index
      }
    }
  }
}
