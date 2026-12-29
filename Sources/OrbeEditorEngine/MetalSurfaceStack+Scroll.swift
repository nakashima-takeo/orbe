import AppKit
import OrbeEditorCore
import simd

struct CommittedSections {
  let list: Int
  let sections: Int
  let ids: [StackSectionID]
  let anchorSurfaces: [Int: Int]
  let revealed: Int?
  var geometry = CommittedGeometry()
}

enum PendingPosition: Equatable {
  case absolute(SIMD2<Double>)
  case destination(ScrollDestination)
}

enum RevealedAnchor: Equatable {
  case top
  case surface(SurfaceAnchor)
}

struct SurfaceAnchor: Equatable {
  let surfaceID: Int
  var target: Target

  enum Target: Equatable {
    case row(LineRow)
    case position(RowPosition)
    case zone(ObjectIdentifier)
  }
}

struct ScrollDestination: Equatable {
  let x: Double
  let id: StackSectionID
  var offset: Double
  let glide: ScrollGlide?
  var anchor: RevealedAnchor
}

struct RevealedSection {
  let id: StackSectionID
  var target: GlideTarget?
  var anchor: RevealedAnchor
}

struct GlideTarget {
  var offset: Double
  var committedY: Double
}

struct ResolvedScroll {
  var position: SIMD2<Double>?
  var glide: ScrollGlide?
  var retargetGlideY: Double?
  var revealed: RevealedSection?
}

extension MetalSurfaceStack {
  func placePosition(_ p: SIMD2<Double>) {
    pendingPosition = .absolute(p)
    pendingScrollDeltaY = 0
    place.flushLater()
  }

  func placeDestination(_ destination: ScrollDestination) {
    pendingPosition = .destination(destination)
    pendingScrollDeltaY = 0
    if destination.glide != nil { activeGlide = true }
    place.flushLater()
  }

  var isGliding: Bool { isGliding(at: CACurrentMediaTime()) }

  func isGliding(at t: Double) -> Bool {
    hasPendingGlide || place.scroll.isGliding(at: t)
  }

  func notifyGlideEndedIfNeeded(at t: Double = CACurrentMediaTime()) {
    guard activeGlide, !isGliding(at: t) else { return }
    activeGlide = false
    delegate?.stackDidEndGlide(self)
  }

  func resolveScroll(at t: Double, shift: Double, limits: LimitsUpdate) -> ResolvedScroll {
    let delta = pendingScrollDeltaY
    switch pendingPosition {
    case .absolute(let p):
      return ResolvedScroll(position: SIMD2(p.x, delta != 0 ? limits.clampY(p.y + delta) : p.y))
    case .destination(let destination):
      if let target = resolvedTarget(
        id: destination.id, offset: destination.offset, delta: delta, limits: limits)
      {
        return ResolvedScroll(
          position: SIMD2(destination.x, target.committedY), glide: destination.glide,
          revealed: RevealedSection(
            id: destination.id, target: destination.glide == nil ? nil : target,
            anchor: destination.anchor))
      }
    case nil:
      break
    }
    var revealed = revealed.flatMap { indexByID[$0.id] == nil ? nil : $0 }
    if let id = revealed?.id, let current = revealed?.target, place.scroll.isGliding(at: t),
      let next = resolvedTarget(id: id, offset: current.offset, delta: delta, limits: limits)
    {
      let retarget =
        (next.committedY != current.committedY || shift != 0 || delta != 0)
        ? next.committedY : nil
      revealed?.target = next
      return ResolvedScroll(retargetGlideY: retarget, revealed: revealed)
    }
    revealed?.target = nil
    guard delta != 0 else { return ResolvedScroll(revealed: revealed) }
    let base = place.scroll.peek(at: t).position
    return ResolvedScroll(
      position: SIMD2(base.x, limits.clampY(base.y + shift + delta)), revealed: revealed)
  }

  private func resolvedTarget(
    id: StackSectionID, offset: Double, delta: Double, limits: LimitsUpdate
  ) -> GlideTarget? {
    guard let index = indexByID[id] else { return nil }
    let top = geometry.top(index)
    let y = limits.clampY(top + offset + delta)
    return GlideTarget(offset: delta != 0 ? y - top : offset, committedY: y)
  }

  var hasPendingGlide: Bool {
    if case .destination(let destination) = pendingPosition { return destination.glide != nil }
    return false
  }

  var hasPendingAbsolutePosition: Bool {
    if case .absolute = pendingPosition { return true }
    return false
  }

  var glideTarget: GlideTarget? { revealed?.target }

  func pruneGlideTarget(at t: Double) {
    if glideTarget != nil, !place.scroll.isGliding(at: t) { revealed?.target = nil }
  }

  func stopGlide() {
    let now = CACurrentMediaTime()
    let hadPending = hasPendingGlide
    if hadPending {
      pendingPosition = nil
    } else if case .destination = pendingPosition {
      placePosition(shownPosition)
    }
    clearRevealed()
    let stopped = place.stopGlide(at: now)
    if stopped { place.wake() }
    if stopped || hadPending { place.syncAfterPositionChange() }
    notifyGlideEndedIfNeeded(at: now)
  }

  func clamp(_ p: SIMD2<Double>, of surface: MetalTextSurface) -> SIMD2<Double> {
    let top = top(of: surface) ?? 0
    let maximum = simd_max(place.scroll.peek(at: CACurrentMediaTime()).limits.maximum, .zero)
    return SIMD2(min(max(0, p.x), maximum.x), min(max(-top, p.y), maximum.y - top))
  }

  func place(_ p: SIMD2<Double>, from surface: MetalTextSurface) {
    placePosition(SIMD2(p.x, p.y + (top(of: surface) ?? 0)))
  }

  func reveal(
    at p: SIMD2<Double>?, from surface: MetalTextSurface, target: SurfaceAnchor.Target,
    glide: ScrollGlide?
  ) {
    guard let index = indexBySurface[ObjectIdentifier(surface)],
      p != nil || pendingPosition != nil || !isGliding
    else { return }
    let id = sectionIDs[index]
    let surfaceID: Int
    if case .zone(let zone) = target, let primary = sections[index].anchorSurface,
      primary.rows.block(ofZoneOrGap: zone) != nil
    {
      surfaceID = primary.id
    } else {
      surfaceID = surface.id
    }
    let anchor = RevealedAnchor.surface(SurfaceAnchor(surfaceID: surfaceID, target: target))
    if p == nil, case .destination(var pending) = pendingPosition, pending.id == id {
      pending.anchor = anchor
      pendingPosition = .destination(pending)
      return
    }
    let glide = p != nil || hasPendingGlide ? glide : nil
    let shown = shownPosition
    let p = p ?? SIMD2(shown.x, shown.y - geometry.top(index))
    placeDestination(ScrollDestination(x: p.x, id: id, offset: p.y, glide: glide, anchor: anchor))
  }

  func shiftPendingPosition(
    by dy: Double, from surface: MetalTextSurface, beforeHeight: Double
  ) {
    guard case .absolute(var position) = pendingPosition,
      let index = indexBySurface[ObjectIdentifier(surface)],
      sections[index].anchorSurface === surface
    else { return }
    let top = geometry.top(index)
    guard position.y >= top,
      index == sections.count - 1 || position.y < top + sections[index].band + beforeHeight
    else { return }
    position.y += dy
    pendingPosition = .absolute(position)
  }

  func shiftRevealed(
    from surface: MetalTextSurface, shift: (inout RevealedAnchor, Double, Double) -> Double
  ) {
    guard let index = indexBySurface[ObjectIdentifier(surface)] else { return }
    let id = sectionIDs[index]
    let viewportHeight = max(0, Double(size.height) - sections[index].band)
    if case .destination(var pending) = pendingPosition, pending.id == id,
      case .surface(let anchor) = pending.anchor, anchor.surfaceID == surface.id
    {
      let dy = shift(&pending.anchor, pending.offset, viewportHeight)
      pending.offset += dy
      pendingPosition = .destination(pending)
    }
    guard var current = revealed, current.id == id,
      case .surface(let anchor) = current.anchor, anchor.surfaceID == surface.id
    else { return }
    let visibleTopY = current.target?.offset ?? visibleTopOfRevealedSection(at: index)
    let dy = shift(&current.anchor, visibleTopY, viewportHeight)
    current.target?.offset += dy
    revealed = current
    if dy != 0 {
      pendingRevealedShift += dy
      place.flushLater()
    }
  }

  private func visibleTopOfRevealedSection(at index: Int) -> Double {
    let now = geometry
    let oldSectionTop =
      committed.flatMap { previous in
        previous.revealed.map { previous.geometry.top($0, now: now) }
      } ?? now.top(index)
    return place.scroll.peek(at: CACurrentMediaTime()).position.y - oldSectionTop
      + pendingRevealedShift
  }

  func pruneStaleRevealedAnchors() {
    if let current = revealed, case .surface = current.anchor,
      !hasLiveSurfaceAnchor(current.anchor, at: indexByID[current.id])
    {
      revealed?.anchor = .top
      pendingRevealedShift = 0
    }
    if case .destination(var pending) = pendingPosition, case .surface = pending.anchor,
      !hasLiveSurfaceAnchor(pending.anchor, at: indexByID[pending.id])
    {
      pending.anchor = .top
      pendingPosition = .destination(pending)
    }
  }

  private func hasLiveSurfaceAnchor(_ anchor: RevealedAnchor, at index: Int?) -> Bool {
    guard case .surface(let anchor) = anchor, let index else { return false }
    return sections[index].surfaces.contains { $0.id == anchor.surfaceID }
  }

  func scrollPages(_ pages: Int) {
    let line = limits().lineHeight
    let y = shownPosition.y
    let top = geometry.sections(from: y, to: y).lowerBound
    let band = sections.indices.contains(top) ? sections[top].band : 0
    scrollBy(Double(pages) * max(line, Double(size.height) - band - line))
  }

  func scrollLines(_ lines: Int) {
    scrollBy(Double(lines) * limits().lineHeight)
  }

  func scrollToDocumentEdge(end: Bool) {
    placePosition(SIMD2(shownPosition.x, end ? max(0, geometry.total - Double(size.height)) : 0))
  }

  var horizontalPosition: CGFloat { CGFloat(shownPosition.x) }

  var verticalPosition: CGFloat { CGFloat(shownPosition.y) }

  func scroll(toX x: CGFloat) {
    placePosition(SIMD2(Double(x), shownPosition.y))
  }

  func adjustScroll(by deltaY: CGFloat) {
    guard deltaY != 0 else { return }
    pendingScrollDeltaY += Double(deltaY)
    place.flushLater()
  }

  func viewY(of row: NumberSelectRow, group: Int, in surface: any TextSurface) -> CGFloat? {
    guard let metal = surface as? MetalTextSurface,
      let index = indexBySurface[ObjectIdentifier(metal)],
      let contentY = metal.contentTop(of: row, group: group)
    else { return nil }
    return CGFloat(geometry.top(index) + sections[index].band + contentY - shownPosition.y)
  }

  private func scrollBy(_ dy: Double) {
    let now = shownPosition
    placePosition(SIMD2(now.x, limits().clampY(now.y + dy)))
  }

  func anchorShift(at t: Double) -> Double {
    anchor(at: t, geometry: geometry).shift
  }

  var anchorSection: AnyHashable? {
    let revealed = resolveScroll(at: CACurrentMediaTime(), shift: 0, limits: limits()).revealed
    return revealed?.id.id ?? visibleSections.first
  }

  func commitSections() {
    _ = geometry
    let anchors =
      committed.flatMap { $0.sections == sectionsRevision ? $0.anchorSurfaces : nil }
      ?? committedAnchorSurfaces()
    committed = CommittedSections(
      list: listRevision, sections: sectionsRevision, ids: sectionIDs, anchorSurfaces: anchors,
      revealed: revealed.flatMap { indexByID[$0.id] })
  }

  private func committedAnchorSurfaces() -> [Int: Int] {
    var anchors: [Int: Int] = [:]
    for surface in mounted {
      guard let index = indexBySurface[ObjectIdentifier(surface)],
        sections[index].anchorSurface === surface
      else { continue }
      anchors[index] = surface.id
    }
    return anchors
  }

  func anchor(at t: Double, geometry now: StackGeometry, usesRevealed: Bool = true) -> (
    shift: Double, surface: MetalTextSurface?
  ) {
    guard let committed, !committed.ids.isEmpty else { return (0, nil) }
    let y = place.scroll.peek(at: t, shift: 0, limits: nil, place: nil).position.y
    let old = committed.geometry
    let anchor = min(old.section(at: y, now: now), committed.ids.count - 1)
    if usesRevealed, let previous = committed.revealed, let revealed,
      let index = indexByID[revealed.id]
    {
      let shift = now.top(index) - old.top(previous, now: now)
      if hasLiveSurfaceAnchor(revealed.anchor, at: index) {
        return (shift + pendingRevealedShift, nil)
      }
      if previous != anchor { return (shift, nil) }
    }
    let same = committed.list == listRevision ? anchor : indexByID[committed.ids[anchor]]
    if let index = same {
      let offset = y - old.top(anchor, now: now)
      if let surface = sections[index].anchorSurface,
        committed.anchorSurfaces[anchor] == surface.id
      {
        return (now.top(index) + offset + surface.pending.shift - y, surface)
      }
      return (now.top(index) + min(offset, now.height(of: index)) - y, nil)
    }
    let after = committed.ids[(anchor + 1)...].lazy.compactMap { self.indexByID[$0] }.first
    let before = committed.ids[..<anchor].reversed().lazy.compactMap { self.indexByID[$0] }.first
    return (((after ?? before).map { now.top($0) } ?? 0) - y, nil)
  }
}
