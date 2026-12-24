import AppKit

/// ハーネスの会話内検索（検索バーの配置と、一致への移動）のトークン。
extension Theme.Layout {
  static let harnessSearchBarTopInset: CGFloat = Theme.Space.step
  /// 発言ジャンプバーの当たりの幅の外側に置く。ジャンプバーの有無で位置を変えない。
  static let harnessSearchBarTrailingInset: CGFloat =
    harnessTurnSpineTrailingInset + harnessTurnSpineBarWidthHover + harnessTurnSpineHitPadLeading
    + Theme.Space.step
  /// 移動の後、一致が検索バーに隠れているとみなす上端からの高さ。
  static let harnessSearchRevealTopInset: CGFloat = 48
}
