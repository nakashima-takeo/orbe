import AppKit
import Metal
import OrbeEditorCore
import QuartzCore
import os

final class Renderer {
  let device: MTLDevice
  let queue: MTLCommandQueue
  let gate: PipelineGate
  let fonts = FontRegistry()
  private var atlases: [AtlasKey: GlyphAtlas] = [:]
  private var slots: [Int: SurfaceSlot] = [:]
  private var places: [Int: PlaceSlot] = [:]
  var buffers: [(buffer: MTLBuffer, busy: Bool)] = []
  private var frameCounter = 0
  private var framePeriod: Double?
  static let gpuLimit = 3
  static let idleTicksBeforePause = 2
  static let wakeBudget = 0.002
  static let gestureSettle = 0.3

  init(device: MTLDevice) {
    self.device = device
    queue = device.makeCommandQueue()!
    gate = PipelineGate(device: device) {
      RenderThread.shared.perform { $0.pipelinesDidBecomeReady() }
    }
  }

  func attach(id: Int, boxes: SurfaceBoxes, config: SurfaceConfig) {
    slots[id] = SurfaceSlot(id: id, boxes: boxes, config: config, device: device)
  }

  func detach(_ id: Int) {
    guard let slot = slots.removeValue(forKey: id) else { return }
    _ = slot.material.clear()
  }

  func attachPlace(
    id: Int, scroll: ScrollBox, box: PlaceBox, notify: @escaping @Sendable () -> Void
  ) {
    places[id] = PlaceSlot(id: id, scroll: scroll, box: box, notify: notify)
  }

  func detachPlace(_ id: Int) {
    guard let place = places.removeValue(forKey: id) else { return }
    place.blinkTimer.map { CFRunLoopTimerInvalidate($0) }
    place.clock?.invalidate()
    place.recorder.flush()
    place.recorder.flushTyping()
  }

  func bind(_ id: Int, target: FrameTarget, clock: FrameClock) {
    guard let place = places[id] else {
      clock.invalidate()
      return
    }
    place.clock?.invalidate()
    place.target = target
    place.clock = clock
    clock.isPaused = false
  }

  func wake(_ id: Int) {
    guard let place = places[id] else { return }
    place.blinkTimer.map { CFRunLoopTimerInvalidate($0) }
    place.blinkTimer = nil
    place.idleTicks = 0
    guard let clock = place.clock, clock.isPaused else { return }
    clock.isPaused = false
    let now = CACurrentMediaTime()
    let target = clock.nextTarget(after: now)
    guard target - now > Self.wakeBudget else { return }
    tick(id, target: target)
  }

  func slot(_ id: Int) -> SurfaceSlot? { slots[id] }

  func place(_ id: Int) -> PlaceSlot? { places[id] }

  private func pipelinesDidBecomeReady() {
    for id in places.keys { wake(id) }
  }

  private struct AtlasKey: Hashable {
    var scale: CGFloat
    var space: CGColorSpace
  }

  func atlas(scale: CGFloat, space: CGColorSpace) -> GlyphAtlas {
    let key = AtlasKey(scale: scale, space: space)
    if let atlas = atlases[key] { return atlas }
    let atlas = GlyphAtlas(device: device, scale: scale, space: space, fonts: fonts)
    atlases[key] = atlas
    return atlas
  }

  func tick(_ id: Int, target: Double) {
    guard let place = places[id], let clock = place.clock, let frameTarget = place.target else {
      return
    }
    guard let pipelines = gate.ready else {
      pause(place, clock)
      return
    }
    place.recorder.period = clock.period
    adoptFramePeriod()
    let tick = Tick(
      place: place, clock: clock, frameTarget: frameTarget, target: target, pipelines: pipelines)
    tickStack(tick)
  }

  struct Tick {
    let place: PlaceSlot
    let clock: FrameClock
    let frameTarget: FrameTarget
    let target: Double
    let pipelines: PipelineGate.Pipelines
  }

  struct Drawn {
    let frame: ScrollBox.Frame
    let target: Double
    let began: Double
    let caretVisible: Bool
    let shaped: Bool
    let mismatch: Bool
    let atlasDirty: Bool
    let moved: Bool
    let fieldRevealed: Bool
  }

  func present(
    _ place: PlaceSlot, _ drawn: Drawn, _ commands: MTLCommandBuffer, _ acquired: AcquiredFrame,
    bufferIndex: Int
  ) {
    let frame = drawn.frame
    frameCounter += 1
    let frameID = frameCounter
    let id = place.id
    place.unpresented += 1
    let moving = place.drawnPosition != frame.position
    let wasAdvancing = place.advancing
    place.drawnScroll = frame.revision
    place.drawnCaretVisible = drawn.caretVisible
    let keystrokes = place.keystrokes
    place.keystrokes.removeAll(keepingCapacity: true)
    place.drawnPosition = frame.position
    place.advancing = frame.advancing
    place.atlasDirty = drawn.atlasDirty
    commands.addCompletedHandler { _ in
      RenderThread.shared.perform { $0.commandsDidComplete(bufferIndex) }
    }
    acquired.present(commands) { time in
      RenderThread.shared.perform { $0.presented(id, frame: frameID, time: time) }
    }
    commands.commit()
    let committed = CACurrentMediaTime()
    place.recorder.drew(
      FrameRecorder.Drawn(
        frame: frameID, target: drawn.target, cpu: committed - drawn.began, shaped: drawn.shaped,
        committed: committed, events: frame.events, keystrokes: keystrokes, moving: moving,
        gesture: frame.gesture, mismatch: drawn.mismatch))
    if frame.advancing || wasAdvancing || frame.settled || drawn.moved || drawn.fieldRevealed {
      place.notify()
    }
    if let last = keystrokes.max() { scheduleTypingFlush(place.id, after: last) }
  }

  private func scheduleTypingFlush(_ id: Int, after keystroke: Double) {
    DispatchQueue.global().asyncAfter(deadline: .now() + FrameRecorder.burstGap + 0.1) {
      RenderThread.shared.perform { renderer in
        guard let place = renderer.place(id), place.recorder.lastKeystroke == keystroke else {
          return
        }
        place.recorder.flushTyping()
      }
    }
  }

  var gpuInflight: Int { buffers.filter(\.busy).count }

  private func adoptFramePeriod() {
    guard let period = places.values.compactMap({ $0.clock?.period }).min(), period != framePeriod
    else { return }
    framePeriod = period
    RenderThread.adopt(framePeriod: period)
  }

  func pause(
    _ place: PlaceSlot, _ clock: FrameClock, blinking caret: CaretMaterial? = nil,
    after drawn: Double = 0, fading: Double? = nil
  ) {
    let blink = caret?.nextBlink(after: drawn)
    let next = [blink, fading].compactMap { $0 }.min()
    if place.blinkTimer == nil, let next {
      let id = place.id
      let wake = clock.nextTarget(after: next) - clock.period / 2
      let fire = CFAbsoluteTimeGetCurrent() + max(0, wake - CACurrentMediaTime())
      let timer = CFRunLoopTimerCreateWithHandler(nil, fire, 0, 0, 0) { _ in
        RenderThread.shared.onThread { $0.wake(id) }
      }
      CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .defaultMode)
      place.blinkTimer = timer
    }
    guard !clock.isPaused else { return }
    clock.isPaused = true
    guard place.recorder.gesture != nil else { return }
    let id = place.id
    let drawn = place.recorder.drawnCount
    DispatchQueue.global().asyncAfter(deadline: .now() + Self.gestureSettle) {
      RenderThread.shared.perform { $0.flushGesture(id, ifNothingDrawnSince: drawn) }
    }
  }

  private func flushGesture(_ id: Int, ifNothingDrawnSince drawn: Int) {
    guard let place = places[id], place.recorder.drawnCount == drawn else { return }
    place.recorder.flush()
  }

  private func presented(_ id: Int, frame: Int, time: Double?) {
    guard let place = places[id] else { return }
    place.unpresented -= 1
    place.recorder.presented(frame: frame, time: time)
    guard place.owed, let clock = place.clock else { return }
    place.owed = false
    tick(id, target: clock.nextTarget(after: CACurrentMediaTime()))
  }

  private func commandsDidComplete(_ index: Int) {
    buffers[index].busy = false
  }

  static func pixelSize(size: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
    (Int((size.width * scale).rounded()), Int((size.height * scale).rounded()))
  }

}
