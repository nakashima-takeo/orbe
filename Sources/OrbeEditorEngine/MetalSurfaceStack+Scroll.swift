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

struct ScrollDestination: Equatable {
  let x: Double
  let id: StackSectionID
  var offset: Double
  let glide: ScrollGlide?
}

struct RevealedSection {
  let id: StackSectionID
  var target: GlideTarget?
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
            id: destination.id, target: destination.glide == nil ? nil : target))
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
    let base = place.scroll.peek(at: t, shift: shift, limits: nil, place: nil).position
    return ResolvedScroll(
      position: SIMD2(base.x, limits.clampY(base.y + delta)), revealed: revealed)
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
    if hadPending { pendingPosition = nil }
    revealed = nil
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

  func reveal(at p: SIMD2<Double>?, from surface: MetalTextSurface, glide: ScrollGlide?) {
    guard let index = indexBySurface[ObjectIdentifier(surface)],
      p != nil || pendingPosition != nil || !isGliding
    else { return }
    let id = sectionIDs[index]
    if p == nil, case .destination(let pending) = pendingPosition, pending.id == id { return }
    let glide = p != nil || hasPendingGlide ? glide : nil
    let shown = shownPosition
    let p = p ?? SIMD2(shown.x, shown.y - geometry.top(index))
    placeDestination(ScrollDestination(x: p.x, id: id, offset: p.y, glide: glide))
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

  func shiftDestination(from surface: MetalTextSurface, shift: (Double) -> Double) {
    guard let index = indexBySurface[ObjectIdentifier(surface)],
      sections[index].anchorSurface === surface
    else { return }
    let id = sectionIDs[index]
    if case .destination(var pending) = pendingPosition, pending.id == id, pending.offset > 0 {
      pending.offset = max(0, pending.offset + shift(pending.offset))
      pendingPosition = .destination(pending)
    }
    if revealed?.id == id, let offset = glideTarget?.offset, offset > 0 {
      revealed?.target?.offset = max(0, offset + shift(offset))
    }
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

  func anchor(at t: Double, geometry now: StackGeometry) -> (
    shift: Double, surface: MetalTextSurface?
  ) {
    guard let committed, !committed.ids.isEmpty else { return (0, nil) }
    let y = place.scroll.peek(at: t, shift: 0, limits: nil, place: nil).position.y
    let old = committed.geometry
    let anchor = min(old.section(at: y, now: now), committed.ids.count - 1)
    if let previous = committed.revealed, previous != anchor,
      let index = revealed.flatMap({ indexByID[$0.id] })
    {
      return (now.top(index) - old.top(previous, now: now), nil)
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
