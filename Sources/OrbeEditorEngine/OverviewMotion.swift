import CoreGraphics
import Foundation

struct OverviewInput: Equatable, Sendable {
  enum Drag: Equatable, Sendable {
    case minimap, vertical, horizontal
  }

  var hovering = false
  var pointer: CGPoint?
  var drag: Drag?
}

struct Fade: Equatable {
  private(set) var shown = false
  private var from = 0.0
  private var start = -Double.infinity

  func value(at t: Double, fadeIn: Double, fadeOut: Double) -> Double {
    let target = shown ? 1.0 : 0.0
    let duration = shown ? fadeIn : fadeOut
    guard duration > 0, t < start + duration else { return target }
    let progress = max(0, (t - start) / duration)
    return from + (target - from) * progress
  }

  func moving(at t: Double, fadeIn: Double, fadeOut: Double) -> Bool {
    value(at: t, fadeIn: fadeIn, fadeOut: fadeOut) != (shown ? 1 : 0)
  }

  mutating func set(_ shown: Bool, at t: Double, fadeIn: Double, fadeOut: Double) {
    guard shown != self.shown else { return }
    from = value(at: t, fadeIn: fadeIn, fadeOut: fadeOut)
    self.shown = shown
    start = t
  }
}

final class OverviewMotion {
  struct ScrollState: Equatable {
    var first: CGFloat
    var visible: CGFloat
    var contentLines: CGFloat
    var x: Double
    var width: Double
    var range: Double
  }

  private var lastState: ScrollState?
  private var lastBaselines = 0
  private var lastChange = -Double.infinity
  private var lastRelease = -Double.infinity
  private var lastInput = OverviewInput()
  private(set) var thumb = Fade()
  private(set) var slider = Fade()
  private(set) var animating = false
  private(set) var wakeAt: Double?

  func due(at t: Double) -> Bool {
    animating || wakeAt.map { t >= $0 } == true
  }

  func thumbOpacity(
    at t: Double, state: ScrollState, baselines: Int, input: OverviewInput,
    reduceMotion: Bool = false, motion: SurfaceConfig.Overview
  ) -> Double {
    if baselines != lastBaselines {
      lastBaselines = baselines
      lastState?.range = state.range
    }
    if let lastState, lastState != state { lastChange = t }
    lastState = state
    let over = input.hovering
    let dragging = input.drag == .vertical || input.drag == .horizontal
    if (lastInput.hovering && !over) || (lastInput.drag != nil && input.drag == nil) {
      lastRelease = t
    }
    lastInput = input
    let delay = motion.hideDelay
    let recent = lastChange > lastRelease && t < lastChange + delay
    let shown = over || dragging || recent
    let (fadeIn, fadeOut) = durations(reduceMotion, motion, fadeOut: motion.fadeOut)
    thumb.set(shown, at: t, fadeIn: fadeIn, fadeOut: fadeOut)
    wakeAt = recent && !over && !dragging ? lastChange + delay : nil
    animating = thumb.moving(at: t, fadeIn: fadeIn, fadeOut: fadeOut)
    return thumb.value(at: t, fadeIn: fadeIn, fadeOut: fadeOut)
  }

  func sliderOpacity(
    at t: Double, shown: Bool, reduceMotion: Bool = false, motion: SurfaceConfig.Overview
  ) -> Double {
    let (fadeIn, fadeOut) = durations(reduceMotion, motion, fadeOut: motion.fadeIn)
    slider.set(shown, at: t, fadeIn: fadeIn, fadeOut: fadeOut)
    if slider.moving(at: t, fadeIn: fadeIn, fadeOut: fadeOut) { animating = true }
    return slider.value(at: t, fadeIn: fadeIn, fadeOut: fadeOut)
  }

  private func durations(
    _ reduceMotion: Bool, _ motion: SurfaceConfig.Overview, fadeOut: Double
  ) -> (Double, Double) {
    reduceMotion ? (0, 0) : (motion.fadeIn, fadeOut)
  }
}
