import CoreGraphics

/// 並列の diff の左右の面の分け方——等分か、境の線を除いた本体の幅に対する左の面の幅の比。
///
/// 等分は比 0.5 と別の状態——左右が必ず同じ幅で、余る 1pt を右端に残す（同じ中身の行が左右で同じ位置で折れる）。比のときは
/// 左の面を比で決め、右の面が残り全部を取る（ドラッグ中に右の面の幅が揺れない）。
enum DiffSideSplit: Equatable {
  case even
  case ratio(CGFloat)

  /// 左右の面の幅と、境を動かせるか。
  struct Widths: Equatable {
    let left: CGFloat
    let right: CGFloat
    let isMovable: Bool
  }

  /// 本体の幅 `width`（境の線を含む）での左右の面の幅。境の線を除いた幅が片側の最小幅の 2 倍に満たなければ、分け方に
  /// 依らず等分で、境は動かせない。比なら左の面を整数に丸め、左右とも最小幅を割らないところに収める。
  func widths(in width: CGFloat) -> Widths {
    let sides = Self.sides(in: width)
    let half = (sides / 2).rounded(.down)
    let minimum = Theme.Layout.editorDiffSideMinWidth
    guard sides >= minimum * 2 else { return Widths(left: half, right: half, isMovable: false) }
    switch self {
    case .even:
      return Widths(left: half, right: half, isMovable: true)
    case .ratio(let ratio):
      let left = Self.clamp((sides * ratio).rounded(), in: sides)
      return Widths(left: left, right: sides - left, isMovable: true)
    }
  }

  /// 本体の幅 `width` で左の面を `left` にする。`left` は整数に丸めてから最小幅の範囲に収め、今の左の面の幅と違うときだけ
  /// 比を書き換える（1pt に満たない揺れでは変わらない）。境を動かせない幅では何もしない。分け方が変わったかを返す。
  mutating func moveDivider(toLeft left: CGFloat, in width: CGFloat) -> Bool {
    let now = widths(in: width)
    guard now.isMovable else { return false }
    let sides = Self.sides(in: width)
    let target = Self.clamp(left.rounded(), in: sides)
    guard target != now.left else { return false }
    self = .ratio(target / sides)
    return true
  }

  /// 境の線を除いた幅。
  private static func sides(in width: CGFloat) -> CGFloat {
    max(0, width - Theme.Stroke.hairline)
  }

  /// 左の面の幅を、左右とも最小幅を割らないところに収める。
  private static func clamp(_ left: CGFloat, in sides: CGFloat) -> CGFloat {
    let minimum = Theme.Layout.editorDiffSideMinWidth
    return min(max(left, minimum), sides - minimum)
  }
}
