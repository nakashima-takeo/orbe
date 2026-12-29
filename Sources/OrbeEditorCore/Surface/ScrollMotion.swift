import Foundation

public enum ScrollMotion: Sendable, Equatable {
  case instant
  case smooth(ScrollGlide)

  public var glide: ScrollGlide? {
    if case .smooth(let glide) = self { return glide }
    return nil
  }
}

public struct ScrollGlide: Sendable, Equatable {
  public var duration: Double
  public var control1: CGPoint
  public var control2: CGPoint

  public init(duration: Double, control1: CGPoint, control2: CGPoint) {
    self.duration = duration
    self.control1 = control1
    self.control2 = control2
  }

  public func progress(at fraction: Double) -> Double {
    let x = min(max(0, fraction), 1)
    guard x > 0, x < 1 else { return x }
    let (x1, y1) = (Double(control1.x), Double(control1.y))
    let (x2, y2) = (Double(control2.x), Double(control2.y))
    func bezier(_ t: Double, _ a: Double, _ b: Double) -> Double {
      let u = 1 - t
      return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
    }
    var low = 0.0
    var high = 1.0
    for _ in 0..<40 {
      let mid = (low + high) / 2
      if bezier(mid, x1, x2) < x { low = mid } else { high = mid }
    }
    return bezier((low + high) / 2, y1, y2)
  }
}
