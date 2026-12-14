import CoreGraphics

/// 並列の diff の左右の面の分け方——等分か、境の線を除いた本体の幅に対する左の面の幅の比。
///
/// 等分は比 0.5 と別の状態——左右が必ず同じ幅で、余る 1pt を右端に残す（同じ中身の行が左右で同じ位置で折れる）。比のときは
/// 左の面を比で決め、右の面が残り全部を取る（ドラッグ中に右の面の幅が揺れない）。左の面の比は `ratios` に収める——並列は
/// 本体の幅 `layout.editorDiffSideWidth` 以上でだけ出るので、どちらの面も読める幅を保つ。
enum DiffSideSplit: Equatable {
  case even
  case ratio(CGFloat)

  /// 左の面の比が取りうる範囲。
  static let ratios: ClosedRange<CGFloat> = 0.2...0.8

  /// 左右の面の幅。
  struct Widths: Equatable {
    let left: CGFloat
    let right: CGFloat
  }

  /// 本体の幅 `width`（境の幅 `dividerWidth` を含む）での左右の面の幅。比なら左の面を整数に丸め、比の範囲に収める。
  func widths(in width: CGFloat, dividerWidth: CGFloat = Theme.Stroke.hairline) -> Widths {
    let sides = Self.sides(in: width, dividerWidth: dividerWidth)
    switch self {
    case .even:
      let half = (sides / 2).rounded(.down)
      return Widths(left: half, right: half)
    case .ratio(let ratio):
      let left = Self.clamp((sides * ratio).rounded(), in: sides)
      return Widths(left: left, right: sides - left)
    }
  }

  /// 本体の幅 `width`（境の幅 `dividerWidth` を含む）で左の面を `left` にする。`left` は整数に丸めてから比の範囲に収め、
  /// 今の左の面の幅と違うときだけ比を書き換える（1pt に満たない揺れでは変わらない）。分け方が変わったかを返す。
  mutating func moveDivider(
    toLeft left: CGFloat, in width: CGFloat, dividerWidth: CGFloat = Theme.Stroke.hairline
  ) -> Bool {
    let sides = Self.sides(in: width, dividerWidth: dividerWidth)
    let target = Self.clamp(left.rounded(), in: sides)
    guard target != widths(in: width, dividerWidth: dividerWidth).left else { return false }
    self = .ratio(target / sides)
    return true
  }

  /// 境を除いた幅。
  private static func sides(in width: CGFloat, dividerWidth: CGFloat) -> CGFloat {
    max(0, width - dividerWidth)
  }

  /// 左の面の幅を、比の範囲に収まる整数の幅にする。
  private static func clamp(_ left: CGFloat, in sides: CGFloat) -> CGFloat {
    min(
      max(left, (sides * ratios.lowerBound).rounded(.up)),
      (sides * ratios.upperBound).rounded(.down))
  }
}
