import CoreGraphics

enum DiffSideSplit: Equatable {
  case even
  case ratio(CGFloat)

  static let ratios: ClosedRange<CGFloat> = 0.2...0.8

  struct Widths: Equatable {
    let left: CGFloat
    let right: CGFloat
  }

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

  mutating func moveDivider(
    toLeft left: CGFloat, in width: CGFloat, dividerWidth: CGFloat = Theme.Stroke.hairline
  ) -> Bool {
    let sides = Self.sides(in: width, dividerWidth: dividerWidth)
    let target = Self.clamp(left.rounded(), in: sides)
    guard target != widths(in: width, dividerWidth: dividerWidth).left else { return false }
    self = .ratio(target / sides)
    return true
  }

  private static func sides(in width: CGFloat, dividerWidth: CGFloat) -> CGFloat {
    max(0, width - dividerWidth)
  }

  private static func clamp(_ left: CGFloat, in sides: CGFloat) -> CGFloat {
    min(
      max(left, (sides * ratios.lowerBound).rounded(.up)),
      (sides * ratios.upperBound).rounded(.down))
  }
}
