import AppKit

extension Theme.Layout {
  static let harnessSearchBarTopInset: CGFloat = Theme.Space.step
  static let harnessSearchBarTrailingInset: CGFloat =
    harnessTurnSpineTrailingInset + harnessTurnSpineBarWidthHover + harnessTurnSpineHitPadLeading
    + Theme.Space.step
  static let harnessSearchRevealTopInset: CGFloat = 48
}
