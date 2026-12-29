import AppKit
import OrbeEditorCore
import os
import simd

struct ScrollInput: Sendable {
  enum Phase: Sendable {
    case none, mayBegin, began, changed, ended, cancelled
  }

  var timestamp: Double
  var delta: SIMD2<Double>
  var precise: Bool
  var phase: Phase
  var momentum: Phase

  init(
    timestamp: Double, delta: SIMD2<Double>, precise: Bool, phase: Phase = .none,
    momentum: Phase = .none
  ) {
    self.timestamp = timestamp
    self.delta = delta
    self.precise = precise
    self.phase = phase
    self.momentum = momentum
  }

  @MainActor
  init(_ event: NSEvent) {
    self.init(
      timestamp: event.timestamp,
      delta: SIMD2(Double(event.scrollingDeltaX), Double(event.scrollingDeltaY)),
      precise: event.hasPreciseScrollingDeltas, phase: Phase(event.phase),
      momentum: Phase(event.momentumPhase))
  }
}

extension ScrollInput.Phase {
  init(_ phase: NSEvent.Phase) {
    switch phase {
    case let p where p.contains(.mayBegin): self = .mayBegin
    case let p where p.contains(.began): self = .began
    case let p where p.contains(.changed): self = .changed
    case let p where p.contains(.ended): self = .ended
    case let p where p.contains(.cancelled): self = .cancelled
    default: self = .none
    }
  }
}

struct ScrollPhysics: Sendable {
  struct Limits: Equatable, Sendable {
    var lastTop: Double = 0
    var lineHeight: Double = 1
    var viewport = SIMD2<Double>(0, 0)
    var longestLine: Double = 0
    var cell: Double = 7
    var wraps = false

    var maximum: SIMD2<Double> {
      SIMD2(
        wraps ? 0 : max(0, longestLine + ScrollPhysics.trailingColumns * cell - viewport.x),
        max(0, lastTop))
    }

    func clampedY(_ position: SIMD2<Double>) -> Double {
      min(max(0, position.y), maximum.y)
    }

    func viewportLines(at position: SIMD2<Double>, rows: RowLayout, lineCount: Int) -> (
      first: CGFloat, visible: CGFloat
    ) {
      let first = rows.firstUnit(atY: clampedY(position), lineCount: lineCount)
      return (CGFloat(first), CGFloat(viewport.y / lineHeight))
    }
  }

  static let stiffness = 20.0
  static let returnTime = 0.08
  static let returnVelocity = 0.31
  static let axisDecay = 0.12
  static let wheelStep = 10.0
  static let trailingColumns = 5.0
  private static let settleDistance = 0.1

  private enum Mode: Sendable {
    case idle
    case tracking
    case returning(from: SIMD2<Double>, velocity: SIMD2<Double>, start: Double)
    case gliding(from: SIMD2<Double>, to: SIMD2<Double>, start: Double, glide: ScrollGlide)
  }

  var limits = Limits()
  private var mode = Mode.idle
  private var position = SIMD2<Double>(0, 0)
  private var axis = SIMD2<Double>(0, 0)
  private var lastEventTime: Double?
  private var velocity = SIMD2<Double>(0, 0)
  private var ignoresMomentum = false

  var maximum: SIMD2<Double> { limits.maximum }

  var isReturning: Bool {
    if case .returning = mode { return true }
    return false
  }

  var isAdvancing: Bool {
    switch mode {
    case .returning, .gliding: true
    case .idle, .tracking: false
    }
  }

  func isGliding(at t: Double) -> Bool {
    guard case .gliding(_, _, let start, let glide) = mode else { return false }
    return t - start < glide.duration
  }

  var isActive: Bool {
    if case .idle = mode { return false }
    return true
  }

  func shown(at t: Double) -> SIMD2<Double> {
    switch mode {
    case .idle, .tracking:
      return position
    case .returning(let from, let velocity, let start):
      let tau = max(0, t - start)
      var p = from
      for a in 0..<2 {
        guard let edge = edge(of: from[a], axis: a) else { continue }
        p[a] =
          edge + (from[a] - edge + Self.returnVelocity * velocity[a] * tau)
          * exp(-tau / Self.returnTime)
      }
      return p
    case .gliding(let from, let to, let start, let glide):
      let fraction = glide.duration > 0 ? (t - start) / glide.duration : 1
      let p = from + (to - from) * glide.progress(at: fraction)
      return SIMD2(p.x, limits.clampedY(p))
    }
  }

  mutating func settle(at t: Double) {
    if case .gliding(_, let to, let start, let glide) = mode {
      if t - start >= glide.duration {
        position = clamp(to)
        mode = .idle
      }
      return
    }
    guard case .returning(let from, _, let start) = mode else { return }
    let tau = t - start
    guard tau > Self.returnTime else { return }
    let p = shown(at: t)
    let done = (0..<2).allSatisfy { a in
      edge(of: from[a], axis: a).map { abs(p[a] - $0) < Self.settleDistance } ?? true
    }
    if done {
      position = clamp(p)
      mode = .idle
    }
  }

  @discardableResult
  mutating func apply(_ input: ScrollInput) -> Bool {
    let t = input.timestamp
    if input.momentum != .none {
      guard !ignoresMomentum else { return false }
      switch input.momentum {
      case .began, .changed:
        let stopped = isAdvancing
        if case .tracking = mode {} else { startTracking(at: t) }
        guard drag(input) else { return stopped }
        if edge(of: position.x, axis: 0) != nil || edge(of: position.y, axis: 1) != nil {
          startReturning(at: t, velocity: velocity)
        }
        return true
      case .ended, .cancelled:
        return release(at: t)
      case .none, .mayBegin:
        return false
      }
    }
    guard input.precise else {
      place(shown(at: t) - input.delta * Self.wheelStep)
      return true
    }
    switch input.phase {
    case .mayBegin:
      guard isAdvancing else { return false }
      startTracking(at: t)
      return true
    case .began:
      let stopped = isAdvancing
      ignoresMomentum = false
      startTracking(at: t)
      return drag(input) || stopped
    case .changed:
      let stopped = isAdvancing
      if case .tracking = mode {} else { startTracking(at: t) }
      return drag(input) || stopped
    case .ended, .cancelled:
      return release(at: t)
    case .none:
      place(shown(at: t) - input.delta)
      return true
    }
  }

  mutating func place(_ p: SIMD2<Double>) {
    position = clamp(p)
    mode = .idle
  }

  mutating func glide(to p: SIMD2<Double>, _ glide: ScrollGlide, at t: Double) {
    let target = clamp(p)
    if case .gliding(let from, _, let start, let current) = mode, t - start < current.duration {
      mode = .gliding(from: from, to: target, start: start, glide: current)
      return
    }
    guard glide.duration > 0 else { return place(target) }
    var from = shown(at: t)
    let reach = limits.viewport.y
    if reach > 0, abs(target.y - from.y) > reach {
      from.y = target.y - (target.y > from.y ? reach : -reach)
    }
    position = from
    mode = .gliding(from: from, to: target, start: t, glide: glide)
  }

  @discardableResult
  mutating func stopGlide(at t: Double) -> Bool {
    guard case .gliding = mode else { return false }
    position = clamp(shown(at: t))
    mode = .idle
    return true
  }

  @discardableResult
  mutating func retargetGlide(toY y: Double) -> Bool {
    guard case .gliding(let from, var to, let start, let glide) = mode else { return false }
    to.y = min(max(0, y), max(0, maximum.y))
    mode = .gliding(from: from, to: to, start: start, glide: glide)
    return true
  }

  mutating func placeX(_ x: Double, at t: Double) {
    let clampedX = min(max(0, x), max(0, maximum.x))
    if case .gliding(var from, var to, let start, let glide) = mode {
      from.x = clampedX
      to.x = clampedX
      mode = .gliding(from: from, to: to, start: start, glide: glide)
      return
    }
    var p = shown(at: t)
    p.x = clampedX
    place(p)
  }

  mutating func shift(by dy: Double) {
    switch mode {
    case .idle, .tracking:
      position.y += dy
    case .returning(let from, let velocity, let start):
      mode = .returning(from: from + SIMD2(0, dy), velocity: velocity, start: start)
    case .gliding(let from, let to, let start, let glide):
      mode = .gliding(
        from: from + SIMD2(0, dy), to: to + SIMD2(0, dy), start: start, glide: glide)
    }
  }

  mutating func setLimits(_ limits: Limits) {
    self.limits = limits
    switch mode {
    case .idle: position = clamp(position)
    case .gliding(let from, let to, let start, let glide):
      mode = .gliding(from: from, to: clamp(to), start: start, glide: glide)
    case .tracking, .returning: break
    }
  }

  private mutating func startTracking(at t: Double) {
    position = shown(at: t)
    axis = .zero
    mode = .tracking
  }

  private mutating func drag(_ input: ScrollInput) -> Bool {
    var d = input.delta
    let elapsed = lastEventTime.map { input.timestamp - $0 }
    if let elapsed { axis *= exp(-max(0, elapsed) / Self.axisDecay) }
    lastEventTime = input.timestamp
    axis += SIMD2(abs(d.x), abs(d.y))
    if axis.y >= axis.x { d.x = 0 } else { d.y = 0 }
    if let elapsed, elapsed > 0 { velocity = -d / elapsed }
    guard d != .zero else { return false }
    for a in 0..<2 { position[a] = moved(position[a], by: -d[a], axis: a) }
    if maximum.x <= 0 { position.x = 0 }
    return true
  }

  private mutating func release(at t: Double) -> Bool {
    guard case .tracking = mode else { return false }
    let p = shown(at: t)
    if edge(of: p.x, axis: 0) != nil || edge(of: p.y, axis: 1) != nil {
      startReturning(at: t, velocity: .zero)
    } else {
      position = p
      mode = .idle
    }
    return true
  }

  private mutating func startReturning(at t: Double, velocity v: SIMD2<Double>) {
    let p = shown(at: t)
    var outward = SIMD2<Double>(0, 0)
    for a in 0..<2 {
      guard let e = edge(of: p[a], axis: a), (p[a] - e) * v[a] > 0 else { continue }
      outward[a] = v[a]
    }
    mode = .returning(from: p, velocity: outward, start: t)
    ignoresMomentum = true
  }

  private func clamp(_ p: SIMD2<Double>) -> SIMD2<Double> {
    simd_clamp(p, .zero, simd_max(maximum, .zero))
  }

  private func edge(of x: Double, axis a: Int) -> Double? {
    if x < 0 { return 0 }
    if x > maximum[a] { return maximum[a] }
    return nil
  }

  private func moved(_ x: Double, by step: Double, axis a: Int) -> Double {
    let y = x + step
    guard let e = edge(of: y, axis: a), (y - e) * step > 0 else { return y }
    let from = (x - e) * step > 0 ? x : e
    return from + (y - from) / Self.stiffness
  }
}
