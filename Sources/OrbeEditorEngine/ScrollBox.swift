import AppKit
import OrbeEditorCore
import os
import simd

final class ScrollBox: Sendable {
  struct Frame: Sendable {
    var position: SIMD2<Double>
    var limits: ScrollPhysics.Limits
    var advancing: Bool
    var settled = false
    var events: [Double]
    var gesture: Int
    var revision: Int
  }

  struct Commit {
    var material: Int?
    var remeasure: Int?
    var shift: Double = 0
    var limits: LimitsUpdate?
    var position: SIMD2<Double>?
    var glide: ScrollGlide?
    var retargetGlideY: Double?
  }

  private let state = OSAllocatedUnfairLock(initialState: ScrollState())

  func commit(_ commit: Commit) {
    state.withLock { $0.commit(commit) }
  }

  func apply(_ input: ScrollInput) -> Bool {
    state.withLock { s in
      if input.phase == .began { s.gesture += 1 }
      guard s.physics.apply(input) else { return false }
      s.revision += 1
      if input.precise, input.phase != .mayBegin { s.pendingEvents.append(input.timestamp) }
      return true
    }
  }

  @discardableResult
  func stopGlide(at t: Double) -> Bool {
    state.withLock { s in
      guard s.physics.stopGlide(at: t) else { return false }
      s.moved()
      return true
    }
  }

  func peek(at t: Double, shift: Double, limits update: LimitsUpdate?, place: SIMD2<Double>?) -> (
    position: SIMD2<Double>, limits: ScrollPhysics.Limits
  ) {
    state.withLock { s in
      var copy = s
      if shift != 0 { copy.physics.shift(by: shift) }
      update?.apply(to: &copy.limits)
      copy.syncLimits(clamping: shift != 0)
      if let place { copy.physics.place(place) }
      return (copy.physics.shown(at: t), copy.limits)
    }
  }

  func reveal(_ x: ClosedRange<Double>, lineWidth: Double, area: Double) -> Bool {
    state.withLock { s in
      let widened = lineWidth > s.limits.longestLine
      if widened {
        s.limits.longestLine = lineWidth
        s.syncLimits()
      }
      let now = CACurrentMediaTime()
      let before = s.physics.shown(at: now).x
      var next = before
      if x.lowerBound < next || x.upperBound - x.lowerBound > area {
        next = x.lowerBound
      } else if x.upperBound > next + area {
        next = x.upperBound - area
      }
      let moved = next != before
      if moved { s.physics.placeX(next, at: now) }
      guard widened || moved else { return false }
      s.moved()
      return true
    }
  }

  func measured(longestLine width: Double, version: Int?) -> Bool {
    state.withLock { s in
      var limits = s.limits
      var baseline = s.unmeasured
      s.unmeasured = false
      if let from = s.remeasureFrom, let version, version >= from {
        limits.longestLine = width
        s.remeasureFrom = nil
        baseline = true
      } else if width > limits.longestLine {
        limits.longestLine = width
      }
      guard limits != s.limits else { return false }
      s.limits = limits
      if baseline { s.baselines += 1 }
      s.syncLimits()
      s.moved()
      return true
    }
  }

  var baselines: Int { state.withLock { $0.baselines } }

  func frame(at t: Double, material: Int) -> Frame {
    state.withLock { s in
      let wasAdvancing = s.physics.isAdvancing
      s.physics.settle(at: t)
      let settled = wasAdvancing && !s.physics.isAdvancing
      let events = s.pendingEvents
      s.pendingEvents.removeAll(keepingCapacity: true)
      s.pairs.removeAll { $0.version <= material }
      let (position, limits) =
        s.pairs.first.map { ($0.position, $0.limits) } ?? (s.physics.shown(at: t), s.limits)
      return Frame(
        position: position, limits: limits, advancing: s.physics.isAdvancing, settled: settled,
        events: events, gesture: s.gesture, revision: s.revision)
    }
  }

  func isGliding(at t: Double) -> Bool {
    state.withLock { $0.physics.isGliding(at: t) }
  }

  func peek(at t: Double) -> (position: SIMD2<Double>, limits: ScrollPhysics.Limits) {
    state.withLock { s in (s.physics.shown(at: t), s.limits) }
  }

  var revision: Int { state.withLock { $0.revision } }
}
