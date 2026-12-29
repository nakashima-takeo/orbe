import AppKit
import OrbeEditorCore
import simd

struct StackShown {
  let t: Double
  let shift: Double
  let limits: LimitsUpdate
  let position: SIMD2<Double>
  let scrollLimits: ScrollPhysics.Limits
  let stamp: Stamp

  struct Stamp {
    let geometry: Int
    let flushes: Int
    let scrollRevision: Int
    let size: CGSize
    let pending: PendingPosition?
    let delta: Double
    let revealed: StackSectionID?
    let revealedAnchor: RevealedAnchor?
    let revealedShift: Double
    let anchor: MetalTextSurface?
    let anchorShift: Double
  }
}

struct SurfaceView {
  let position: SIMD2<Double>
  let clampedY: Double
  let limits: ScrollPhysics.Limits
}

extension MetalSurfaceStack {
  func shown(at t: Double, usesRevealed: Bool = true) -> StackShown {
    let anchor = anchor(at: t, geometry: geometry, usesRevealed: usesRevealed)
    let limits = limits()
    let placed = resolveScroll(at: t, shift: anchor.shift, limits: limits).position
    let peeked = place.scroll.peek(at: t, shift: anchor.shift, limits: limits, place: placed)
    return StackShown(
      t: t, shift: anchor.shift, limits: limits, position: peeked.position,
      scrollLimits: peeked.limits,
      stamp: StackShown.Stamp(
        geometry: geometryVersion, flushes: flushes, scrollRevision: place.scrollRevision,
        size: size, pending: pendingPosition,
        delta: pendingScrollDeltaY, revealed: revealed?.id, revealedAnchor: revealed?.anchor,
        revealedShift: pendingRevealedShift, anchor: anchor.surface,
        anchorShift: anchor.surface?.pending.shift ?? 0))
  }

  func isCurrent(_ shown: StackShown) -> Bool {
    _ = geometry
    let stamp = shown.stamp
    return stamp.geometry == geometryVersion && stamp.flushes == flushes
      && stamp.scrollRevision == place.scrollRevision && stamp.size == size
      && stamp.pending == pendingPosition && stamp.delta == pendingScrollDeltaY
      && stamp.revealed == revealed?.id && stamp.revealedAnchor == revealed?.anchor
      && stamp.revealedShift == pendingRevealedShift
      && (stamp.anchor?.pending.shift ?? 0) == stamp.anchorShift
  }

  func withShown<T>(_ shown: StackShown? = nil, _ body: () -> T) -> T {
    let saved = scopedShown
    if let shown { scopedShown = shown }
    shownScopeDepth += 1
    defer {
      shownScopeDepth -= 1
      scopedShown = saved
    }
    return body()
  }

  func currentShown(at t: Double = CACurrentMediaTime()) -> StackShown {
    guard shownScopeDepth > 0 else { return shown(at: t) }
    if let scopedShown, isCurrent(scopedShown) { return scopedShown }
    let fresh = shown(at: t)
    scopedShown = fresh
    return fresh
  }

  var shownPosition: SIMD2<Double> { currentShown().position }

  func firstVisibleSurfaceView(
    of surface: MetalTextSurface, in cache: StackShownCache, applyingPendingPlace: Bool
  ) -> SurfaceView {
    let view = revealed == nil ? cache.shown(of: self) : shown(at: cache.t, usesRevealed: false)
    return surfaceView(of: surface, in: view, applyingPendingPlace: applyingPendingPlace)
  }

  func surfaceView(
    of surface: MetalTextSurface, in shown: StackShown, applyingPendingPlace: Bool = true
  ) -> SurfaceView {
    let top = top(of: surface) ?? 0
    return surfaceView(of: surface, top: top, in: shown, applyingPendingPlace: applyingPendingPlace)
  }

  func surfaceViews(in shown: StackShown) -> [(surface: MetalTextSurface, view: SurfaceView)] {
    let geometry = geometry
    return mounted.map { surface in
      let top = indexBySurface[ObjectIdentifier(surface)].map { geometry.top($0) } ?? 0
      return (surface, surfaceView(of: surface, top: top, in: shown, applyingPendingPlace: true))
    }
  }

  private func surfaceView(
    of surface: MetalTextSurface, top: Double, in shown: StackShown, applyingPendingPlace: Bool
  ) -> SurfaceView {
    var view =
      applyingPendingPlace
      ? (position: shown.position, limits: shown.scrollLimits)
      : place.scroll.peek(at: shown.t, shift: shown.shift, limits: shown.limits, place: nil)
    if let request = surface.transaction?.scrollTo, !request.isEmpty {
      let p = surface.position(
        request, over: SIMD2(view.position.x, view.position.y - top),
        in: surface.currentContent?.text)
      view = place.scroll.peek(
        at: shown.t, shift: shown.shift, limits: shown.limits, place: SIMD2(p.x, p.y + top))
    }
    var limits = ScrollPhysics.Limits()
    (surface.pending.limits ?? surface.stackedLimits)?.apply(to: &limits)
    if surface.arrangement.placing.drawsOverview {
      limits.longestLine = view.limits.longestLine - view.limits.viewport.x + limits.viewport.x
    }
    return SurfaceView(
      position: SIMD2(limits.wraps ? 0 : view.position.x, view.position.y - top),
      clampedY: view.limits.clampedY(view.position) - top, limits: limits)
  }

  func scrollState(of surface: MetalTextSurface, at t: Double, applyingPendingPlace: Bool = true)
    -> (position: SIMD2<Double>, limits: ScrollPhysics.Limits)
  {
    let view = surfaceView(
      of: surface, in: currentShown(at: t), applyingPendingPlace: applyingPendingPlace)
    return (view.position, view.limits)
  }
}

@MainActor
final class StackShownCache {
  let t = CACurrentMediaTime()
  private var shown: [ObjectIdentifier: StackShown] = [:]

  func shown(of stack: MetalSurfaceStack) -> StackShown {
    let id = ObjectIdentifier(stack)
    if let cached = shown[id], stack.isCurrent(cached) { return cached }
    let fresh = stack.shown(at: t)
    shown[id] = fresh
    return fresh
  }
}
