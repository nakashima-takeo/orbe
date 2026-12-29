import QuartzCore
import simd

struct ScrollState: Sendable {
  var physics = ScrollPhysics()
  var revision = 0
  var gesture = 0
  var limits = ScrollPhysics.Limits()
  var pendingEvents: [Double] = []
  var remeasureFrom: Int?
  var unmeasured = true
  var baselines = 0
  var pairs: [Pair] = []

  struct Pair: Sendable {
    var position: SIMD2<Double>
    var limits: ScrollPhysics.Limits
    var version: Int
  }

  mutating func syncLimits(clamping: Bool = false) {
    if clamping || limits != physics.limits { physics.setLimits(limits) }
  }

  mutating func moved() {
    revision += 1
  }

  mutating func commit(_ commit: ScrollBox.Commit) {
    if let from = commit.remeasure { remeasureFrom = from }
    guard changes(commit) else { return }
    let now = CACurrentMediaTime()
    if let material = commit.material {
      pairs.append(Pair(position: physics.shown(at: now), limits: limits, version: material))
    }
    if commit.shift != 0 { physics.shift(by: commit.shift) }
    commit.limits?.apply(to: &limits)
    syncLimits(clamping: commit.shift != 0)
    if let p = commit.position {
      if let glide = commit.glide {
        physics.glide(to: p, glide, at: now)
      } else {
        physics.place(p)
      }
    } else if let y = commit.retargetGlideY {
      if !physics.retargetGlide(toY: y), !physics.isActive {
        physics.place(SIMD2(physics.shown(at: now).x, y))
      }
    }
    moved()
  }

  private func changes(_ commit: ScrollBox.Commit) -> Bool {
    guard commit.shift == 0, commit.position == nil, commit.retargetGlideY == nil else {
      return true
    }
    guard let update = commit.limits else { return false }
    var updated = limits
    update.apply(to: &updated)
    return updated != limits
  }
}
