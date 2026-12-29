import AppKit
import OrbeEditorCore
import QuartzCore
import simd

extension SurfacePlace {
  @discardableResult
  func syncAfterPositionChange(reusing reused: StackShown? = nil) -> StackShown {
    let shown = currentShown(reusing: reused)
    let key = PositionKey(shown, in: stack)
    guard key != synced else { return shown }
    synced = key
    for (surface, view) in stack.surfaceViews(in: shown) {
      surface.refreshViewport(position: view.position, clampedY: view.clampedY, limits: view.limits)
    }
    stack.refreshSections(at: shown.position.y)
    markPointerDirtyIfMoved(shown)
    return shown
  }

  func viewportDidRefresh(in shown: StackShown) {
    if let synced, synced != PositionKey(shown, in: stack) { self.synced = nil }
  }

  func markPointerDirtyIfMoved(_ shown: StackShown) {
    if PositionKey.pointer(of: shown, in: stack) != pointerSynced { markPointerDirty() }
  }

  func markPointerDirty() {
    guard pointerDepth == 0 else { return }
    pointerDirty = true
    flushLater()
  }

  func refreshPointerNow(reusing reused: StackShown? = nil) {
    guard pointerDepth == 0 else { return }
    guard viewIfLoaded != nil else {
      pointerDirty = false
      return
    }
    pointerDirty = true
    refreshPointerIfDirty(at: currentShown(reusing: reused))
  }

  private func currentShown(reusing reused: StackShown?) -> StackShown {
    if let reused, stack.isCurrent(reused) { return reused }
    return stack.shown(at: CACurrentMediaTime())
  }

  func pointerScope(shown: StackShown? = nil, _ body: () -> Void) {
    pointerDepth += 1
    stack.withShown(shown, body)
    pointerDepth -= 1
  }

  var isRefreshingPointer: Bool { pointerDepth > 0 }

  var hasPointerTargets: Bool {
    stack.hasInteractivePointerTargets
      || stack.mounted.contains(where: \.hasInteractivePointerTargets)
      || viewIfLoaded?.hasHoveredLink == true
  }

  func notePointerTargets() {
    pointerTargetsHeld = hasPointerTargets
  }

  func refreshPointerIfDirty(at shown: StackShown) {
    guard pointerDirty else { return }
    pointerDirty = false
    pointerSynced = PositionKey.pointer(of: shown, in: stack)
    guard hasPointerTargets || pointerTargetsHeld else { return }
    viewIfLoaded?.refreshPointer(at: shown)
  }
}

struct PositionKey: Equatable {
  let position: SIMD2<Double>
  let limits: ScrollPhysics.Limits
  let list: Int
  let sections: Int
  let geometry: Int
  let nearby: CGFloat

  @MainActor
  init(_ shown: StackShown, in stack: MetalSurfaceStack) {
    position = shown.position
    limits = shown.scrollLimits
    list = stack.listRevision
    sections = stack.sectionsRevision
    geometry = stack.geometryVersion
    nearby = stack.layout.nearbyScreens
  }

  @MainActor
  static func pointer(of shown: StackShown, in stack: MetalSurfaceStack) -> PointerKey {
    PointerKey(
      position: shown.position, list: stack.listRevision, sections: stack.sectionsRevision,
      geometry: stack.geometryVersion)
  }
}

struct PointerKey: Equatable {
  let position: SIMD2<Double>
  let list: Int
  let sections: Int
  let geometry: Int
}
