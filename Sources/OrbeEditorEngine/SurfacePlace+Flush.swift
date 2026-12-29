import AppKit
import OrbeEditorCore
import QuartzCore
import simd

struct Pending {
  var writes: [@Sendable (inout FrameMaterial) -> Void] = []
  var content: SurfaceContent?
  var limits: LimitsUpdate?
  var shift: Double = 0
  var remeasure: Int?

  var isEmpty: Bool {
    writes.isEmpty && limits == nil && remeasure == nil && shift == 0
  }
}

struct LimitsUpdate: Equatable, Sendable {
  var lastTop: Double
  var lineHeight: Double
  var viewport: SIMD2<Double>
  var cell: Double
  var wraps: Bool

  func apply(to limits: inout ScrollPhysics.Limits) {
    limits.lastTop = lastTop
    limits.lineHeight = lineHeight
    limits.viewport = viewport
    limits.cell = cell
    limits.wraps = wraps
  }

  func clampY(_ y: Double) -> Double {
    min(max(0, y), max(0, lastTop))
  }
}

extension SurfacePlace {
  func inputScope(_ body: () -> Void) {
    inputDepth += 1
    body()
    inputDepth -= 1
    if inputDepth == 0 { flush() }
  }

  func flushLater() {
    guard inputDepth == 0 else { return }
    FlushScheduler.shared.schedule(self)
  }

  func flush() {
    FlushScheduler.shared.cancel(self)
    let inherited = pendingInputShown
    pendingInputShown = nil
    let now = CACurrentMediaTime()
    let wasGliding = stack.glideTarget != nil || stack.activeGlide
    guard hasChanges || wasGliding || pointerDirty else { return }
    if !hasChanges, wasGliding { stack.pruneGlideTarget(at: now) }
    let shown =
      if let inherited, !hasChanges, stack.isCurrent(inherited) {
        inherited
      } else {
        stack.shown(at: now)
      }
    stack.paintHeaders(at: shown.position.y)
    let startsGlide = stack.hasPendingGlide
    if !startsGlide {
      markPointerDirtyIfMoved(shown)
      refreshPointerIfDirty(at: shown)
    }
    let commits = hasChanges
    if commits { commit() }
    let synced = syncAfterPositionChange(reusing: commits ? nil : shown)
    if startsGlide {
      markPointerDirtyIfMoved(synced)
      refreshPointerIfDirty(at: synced)
    }
    if !hasChanges, !pointerDirty { FlushScheduler.shared.cancel(self) }
    stack.notifyGlideEndedIfNeeded()
  }

  private var hasChanges: Bool {
    stack.isDirty || stack.pendingPosition != nil || stack.pendingScrollDeltaY != 0
      || stack.pendingRevealedShift != 0 || stack.mounted.contains { !$0.pending.isEmpty }
  }

  private func commit() {
    let limits = stack.limits()
    let scrollNow = CACurrentMediaTime()
    let shift = stack.anchorShift(at: scrollNow)
    let resolved = stack.resolveScroll(at: scrollNow, shift: shift, limits: limits)
    let reshaped = limits != stack.committedLimits
    let write = stack.didFlush(limits: limits, revealed: resolved.revealed)
    let changed = stack.mounted.filter { !$0.pending.isEmpty }
    let outs = changed.map { surface in
      let out = surface.takePending()
      if let limits = out.limits { surface.stackedLimits = limits }
      return out
    }
    FlushScheduler.shared.cancel(self)
    let revision = box.revision + 1
    scroll.commit(
      ScrollBox.Commit(
        material: revision, remeasure: outs.contains { $0.remeasure != nil } ? revision : nil,
        shift: shift, limits: reshaped ? limits : nil, position: resolved.position,
        glide: resolved.glide, retargetGlideY: resolved.retargetGlideY))
    let written = box.update { material in
      write?(&material)
      for (surface, out) in zip(changed, outs) where !out.writes.isEmpty {
        surface.material.update { material in
          for write in out.writes { write(&material) }
        }
      }
    }
    precondition(written == revision, "置き場の箱を書くのは main の出す 1 か所だけ")
    wake()
  }

  func wake() {
    let id = id
    RenderThread.shared.perform { $0.wake(id) }
  }
}

extension MetalTextSurface {
  func inputScope(_ body: () -> Void) {
    guard let place else {
      body()
      flush()
      return
    }
    place.inputScope(body)
  }

  func input(keystroke: Double? = nil, _ body: () -> Void) {
    inputScope { transact(keystroke: keystroke, body) }
  }

  func flushLater() {
    if let place {
      place.flushLater()
    } else {
      FlushScheduler.shared.schedule(self)
    }
  }

  func flush() {
    if let place {
      place.flush()
      return
    }
    FlushScheduler.shared.cancel(self)
    let writes = takePending().writes
    guard !writes.isEmpty else { return }
    material.update { material in
      for write in writes { write(&material) }
    }
  }

  var pairGroup: [MetalTextSurface] {
    guard let partner else { return [self] }
    return leadsPair ? [self, partner] : [partner, self]
  }

  func scrollState(at t: Double = CACurrentMediaTime(), applyingPendingPlace: Bool = true) -> (
    position: SIMD2<Double>, limits: ScrollPhysics.Limits
  ) {
    place?.scrollState(of: self, at: t, applyingPendingPlace: applyingPendingPlace)
      ?? (.zero, ScrollPhysics.Limits())
  }
}

@MainActor
protocol Flushing: AnyObject {
  var id: Int { get }
  func flush()
}

extension SurfacePlace: Flushing {}

extension MetalTextSurface: Flushing {}

@MainActor
final class FlushScheduler {
  static let shared = FlushScheduler()

  private final class Entry {
    weak var target: (any Flushing)?
    init(_ target: any Flushing) { self.target = target }
  }

  private var waiting: [Int: Entry] = [:]
  private var observer: CFRunLoopObserver?
  var wakeMain: () -> Void = { CFRunLoopWakeUp(CFRunLoopGetMain()) }

  func schedule(_ target: any Flushing) {
    guard waiting[target.id] == nil else { return }
    waiting[target.id] = Entry(target)
    installIfNeeded()
  }

  func cancel(_ target: any Flushing) {
    waiting[target.id] = nil
  }

  private func installIfNeeded() {
    guard observer == nil else { return }
    let observer = CFRunLoopObserverCreateWithHandler(
      nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue, true,
      CFIndex.max
    ) { _, _ in
      MainActor.assumeIsolated { FlushScheduler.shared.flushAll() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    self.observer = observer
  }

  private func flushAll() {
    guard !waiting.isEmpty else { return }
    let entries = waiting.values
    waiting.removeAll()
    for entry in entries { entry.target?.flush() }
    if !waiting.isEmpty { wakeMain() }
  }
}
