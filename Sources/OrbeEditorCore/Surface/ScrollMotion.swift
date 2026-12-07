import Foundation

/// 位置を置くときの送り方——一瞬か、なめらか（今の位置から目的地まで、動き `ScrollGlide` で送る）。
///
/// なめらかに送る間の決まり:
/// - 送っている途中に、なめらかな位置がまた置かれたら、今の動きを続けたまま目的地だけを替える（始まりの時刻と始まりの位置は
///   保つ）。
/// - 新しく送り始めるとき、目的地が今の位置から見えている高さより遠ければ、目的地から見えている高さだけ手前まで一瞬で寄せて
///   から、残りを送る。
/// - 面の並びでは、送っている間に目的地の区画より上の高さが変わっても、目的地は同じ区画の同じ位置を指したまま。
/// - 利用者のスクロール・つまみのドラッグ・キーの移動で、動きはその位置で止まる。一瞬の位置が置かれたら、それに従う。
/// - 「視差効果を減らす」の間は、一瞬として扱う。
public enum ScrollMotion: Sendable, Equatable {
  case instant
  case smooth(ScrollGlide)

  /// なめらかなら、その動き。
  public var glide: ScrollGlide? {
    if case .smooth(let glide) = self { return glide }
    return nil
  }
}

/// なめらかに送る動き——時間（秒）と、進み方の 3 次ベジェ曲線の制御点 2 つ（端は (0, 0) と (1, 1)。CSS の `cubic-bezier` と
/// 同じ）。
public struct ScrollGlide: Sendable, Equatable {
  public var duration: Double
  public var control1: CGPoint
  public var control2: CGPoint

  public init(duration: Double, control1: CGPoint, control2: CGPoint) {
    self.duration = duration
    self.control1 = control1
    self.control2 = control2
  }

  /// 時間の割合 `fraction`（0〜1 に収める）での、目的地までの位置の進み（0〜1）。
  public func progress(at fraction: Double) -> Double {
    let x = min(max(0, fraction), 1)
    guard x > 0, x < 1 else { return x }
    let (x1, y1) = (Double(control1.x), Double(control1.y))
    let (x2, y2) = (Double(control2.x), Double(control2.y))
    func bezier(_ t: Double, _ a: Double, _ b: Double) -> Double {
      let u = 1 - t
      return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
    }
    // x(t) は制御点の x が 0〜1 の間で単調に増えるので、二分法で x(t) = x の t を求める。
    var low = 0.0
    var high = 1.0
    for _ in 0..<40 {
      let mid = (low + high) / 2
      if bezier(mid, x1, x2) < x { low = mid } else { high = mid }
    }
    return bezier((low + high) / 2, y1, y2)
  }
}
