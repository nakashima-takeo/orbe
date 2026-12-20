import CoreGraphics
import Foundation

/// 隠しギミックの軌道計算が参照するウィンドウ寸法とボタン原点（`AppShell` ルート座標系）。
struct GearGimmickGeometry: Equatable {
  let windowSize: CGSize
  let originRect: CGRect

  var home: CGPoint { CGPoint(x: originRect.midX, y: originRect.midY) }
}

/// 任意の経過時刻におけるギアの描画姿勢（中心座標・回転角・不透明度）。
struct GearGimmickPose: Equatable {
  let center: CGPoint
  let angle: Double
  let opacity: Double
}

/// 案 A（TopBar 下辺沿い）と案 C（ウィンドウ右枠→下枠）の純粋軌道計算。
enum GearGimmickTrack {
  static let gearSize: CGFloat = 14
  static let rollRadius: CGFloat = gearSize / 2
  static let degPerPt: Double = 180.0 / (.pi * Double(rollRadius))
  static let offscreenLeftX: CGFloat = -18
  static let offscreenRightMargin: CGFloat = 16

  /// 経過時刻 `elapsed`（秒）に対応するギアの姿勢を返す。範囲外は `0...kind.duration` にクランプする。
  static func pose(
    kind: GearGimmickKind, elapsed: TimeInterval, geometry: GearGimmickGeometry
  ) -> GearGimmickPose {
    let duration = kind.duration
    let p = duration > 0 ? min(max(elapsed / duration, 0), 1) : 1
    let segments: [Segment] =
      switch kind {
      case .topBarRoll: topBarRollSegments(geometry)
      case .windowPerimeter: windowPerimeterSegments(geometry)
      }
    return sample(segments: segments, progress: p)
  }

  private static func topBarRollSegments(_ geo: GearGimmickGeometry) -> [Segment] {
    let home = geo.home
    let trackY = max(home.y + 2, Chrome.headerHeight - 7.5)
    let rightX = geo.windowSize.width + offscreenRightMargin
    let rollDist = (home.x - 8) - offscreenLeftX
    let endRollAngle = 24.0 - Double(rollDist) * degPerPt
    let returnStartAngle = 90.0 + Double(rightX - home.x) * degPerPt

    let p0 = pose(home.x, home.y, 90, 1)
    let p1 = pose(home.x - 1, home.y, 82, 1)
    let p2 = pose(home.x + 1.2, home.y + 0.5, 98, 1)
    let p3 = pose(home.x - 0.8, home.y, 86, 1)
    let p4 = pose(home.x, trackY, 90, 1)
    let p5 = pose(home.x - 3, trackY - 2, 65, 1)
    let p6 = pose(home.x - 8, trackY, 24, 1)
    let p7 = pose(offscreenLeftX, trackY, endRollAngle, 1)
    let p8 = pose(offscreenLeftX, trackY, endRollAngle, 0)
    let p9 = pose(rightX, home.y, returnStartAngle, 0)
    let p10 = pose(rightX, home.y, returnStartAngle, 1)

    return [
      Segment(0.000, 0.040, from: p0, to: p1),
      Segment(0.040, 0.080, from: p1, to: p2),
      Segment(0.080, 0.110, from: p2, to: p3),
      Segment(0.110, 0.160, from: p3, to: p4, easing: .cubic(0.55, 0, 1, 0.45)),
      Segment(0.160, 0.200, from: p4, to: p5, easing: .easeOut),
      Segment(0.200, 0.240, from: p5, to: p6, easing: .easeIn),
      Segment(0.240, 0.700, from: p6, to: p7, easing: .cubic(0.28, 0.02, 0.72, 1)),
      Segment(0.700, 0.705, from: p7, to: p8),
      Segment(0.705, 0.815, from: p8, to: p9, snapAtMidpoint: true),
      Segment(0.815, 0.820, from: p9, to: p10),
      Segment(0.820, 1.000, from: p10, to: p0, easing: .cubic(0.22, 1.08, 0.36, 1)),
    ]
  }

  private static func windowPerimeterSegments(_ geo: GearGimmickGeometry) -> [Segment] {
    let home = geo.home
    let rightX = geo.windowSize.width + offscreenRightMargin
    let rightWallX = max(home.x, geo.windowSize.width - 10)
    let bottomFloorY = max(home.y + 12, geo.windowSize.height - 9)
    let dropDist = bottomFloorY - (home.y + 2)
    let atBottomRight = 130.0 - Double(dropDist) * degPerPt
    let leftDist = (rightWallX - 23) - offscreenLeftX
    let endLeftAngle = (atBottomRight - 155.0) - Double(leftDist) * degPerPt
    let returnStartAngle = 90.0 + Double(rightX - home.x) * degPerPt

    let p0 = pose(home.x, home.y, 90, 1)
    let p1 = pose(home.x + 2, home.y, 106, 1)
    let p2 = pose(rightWallX, home.y + 2, 130, 1)
    let p3 = pose(rightWallX, bottomFloorY, atBottomRight, 1)
    let p4 = pose(rightWallX - 11, bottomFloorY - 7, atBottomRight - 70, 1)
    let p5 = pose(rightWallX - 23, bottomFloorY, atBottomRight - 155, 1)
    let p6 = pose(offscreenLeftX, bottomFloorY, endLeftAngle, 1)
    let p7 = pose(offscreenLeftX, bottomFloorY, endLeftAngle, 0)
    let p8 = pose(rightX, home.y, returnStartAngle, 0)
    let p9 = pose(rightX, home.y, returnStartAngle, 1)

    return [
      Segment(0.000, 0.050, from: p0, to: p1),
      Segment(0.050, 0.110, from: p1, to: p2, easing: .easeIn),
      Segment(0.110, 0.340, from: p2, to: p3, easing: .cubic(0.45, 0.05, 0.85, 0.95)),
      Segment(0.340, 0.390, from: p3, to: p4, easing: .easeOut),
      Segment(0.390, 0.440, from: p4, to: p5, easing: .easeIn),
      Segment(0.440, 0.780, from: p5, to: p6, easing: .cubic(0.25, 0.05, 0.7, 1)),
      Segment(0.780, 0.785, from: p6, to: p7),
      Segment(0.785, 0.855, from: p7, to: p8, snapAtMidpoint: true),
      Segment(0.855, 0.860, from: p8, to: p9),
      Segment(0.860, 1.000, from: p9, to: p0, easing: .cubic(0.22, 1.08, 0.36, 1)),
    ]
  }

  private static func pose(
    _ x: CGFloat, _ y: CGFloat, _ angle: Double, _ opacity: Double
  ) -> GearGimmickPose {
    GearGimmickPose(center: CGPoint(x: x, y: y), angle: angle, opacity: opacity)
  }

  private static func sample(segments: [Segment], progress p: Double) -> GearGimmickPose {
    guard let first = segments.first, let last = segments.last else {
      return GearGimmickPose(center: .zero, angle: 90, opacity: 1)
    }
    if p <= first.start { return first.from }
    if p >= last.end { return last.to }

    for seg in segments where p >= seg.start && p <= seg.end {
      return seg.evaluate(at: p)
    }
    return last.to
  }

  private struct Segment {
    let start: Double
    let end: Double
    let from: GearGimmickPose
    let to: GearGimmickPose
    let easing: Easing
    let snapAtMidpoint: Bool

    init(
      _ start: Double, _ end: Double, from: GearGimmickPose, to: GearGimmickPose,
      easing: Easing = .linear, snapAtMidpoint: Bool = false
    ) {
      self.start = start
      self.end = end
      self.from = from
      self.to = to
      self.easing = easing
      self.snapAtMidpoint = snapAtMidpoint
    }

    func evaluate(at p: Double) -> GearGimmickPose {
      if snapAtMidpoint {
        return p < (start + end) * 0.5 ? from : to
      }
      let span = end - start
      let t = span > 0 ? min(max((p - start) / span, 0), 1) : 1
      let e = easing.evaluate(t)
      let x = from.center.x + (to.center.x - from.center.x) * CGFloat(e)
      let y = from.center.y + (to.center.y - from.center.y) * CGFloat(e)
      let angle = from.angle + (to.angle - from.angle) * e
      let opacity = from.opacity + (to.opacity - from.opacity) * e
      return GearGimmickPose(center: CGPoint(x: x, y: y), angle: angle, opacity: opacity)
    }
  }

  private enum Easing {
    case linear
    case cubic(Double, Double, Double, Double)

    static let easeIn = Easing.cubic(0.42, 0, 1, 1)
    static let easeOut = Easing.cubic(0, 0, 0.58, 1)

    func evaluate(_ t: Double) -> Double {
      if t <= 0 { return 0 }
      if t >= 1 { return 1 }
      switch self {
      case .linear:
        return t
      case .cubic(let x1, let y1, let x2, let y2):
        let u = solveParameter(forX: t, x1: x1, x2: x2)
        return sampleBezier(u, p1: y1, p2: y2)
      }
    }

    private func sampleBezier(_ u: Double, p1: Double, p2: Double) -> Double {
      let c = 3 * p1
      let b = 3 * (p2 - p1) - c
      let a = 1 - c - b
      return ((a * u + b) * u + c) * u
    }

    private func sampleBezierDerivative(_ u: Double, p1: Double, p2: Double) -> Double {
      let c = 3 * p1
      let b = 3 * (p2 - p1) - c
      let a = 1 - c - b
      return (3 * a * u + 2 * b) * u + c
    }

    private func solveParameter(forX target: Double, x1: Double, x2: Double) -> Double {
      var u = target
      for _ in 0..<6 {
        let error = sampleBezier(u, p1: x1, p2: x2) - target
        if abs(error) < 1e-7 { return u }
        let slope = sampleBezierDerivative(u, p1: x1, p2: x2)
        if abs(slope) < 1e-6 { break }
        let next = u - error / slope
        if next < 0 || next > 1 { break }
        u = next
      }
      var low = 0.0
      var high = 1.0
      u = target
      for _ in 0..<18 {
        let val = sampleBezier(u, p1: x1, p2: x2)
        if abs(val - target) < 1e-7 { return u }
        if val < target { low = u } else { high = u }
        u = (low + high) * 0.5
      }
      return u
    }
  }
}
