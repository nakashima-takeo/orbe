import AppKit

/// ホバーチップの配置隅・許容幅を決める純ロジック（AppKit 非 flipped 座標系: 左下原点）。
enum LinkHoverPlacement {
  enum Corner: Equatable { case bottomLeft, bottomRight, topLeft }

  struct Result: Equatable {
    let corner: Corner
    let maxWidth: CGFloat
  }

  static let inset: CGFloat = Theme.Space.step
  static let paddingVertical: CGFloat = Theme.Space.tick
  static let paddingHorizontal: CGFloat = 9
  static let cornerRadius: CGFloat = 7
  static let avoidanceMarginX: CGFloat = 12
  static let avoidanceBandHeight: CGFloat = 44
  static let toastReservedTrailing: CGFloat =
    UpdateToastView.cardWidth + Theme.Space.bar + Theme.Space.step
  static let searchBarReservedTrailing: CGFloat =
    SearchBar.barWidth + SearchBar.trailingInset + Theme.Space.step
  static let minReadableWidth: CGFloat = 280
  static let horizontalChrome: CGFloat = paddingHorizontal * 2 + Theme.Stroke.hairline * 2 + 2

  /// ポインタ座標・ビューポート寸法・推定チップ幅・更新トースト可視・上端右側占有幅から配置隅と許容幅を決める。
  static func resolve(
    pointer: NSPoint,
    viewportSize: CGSize,
    estimatedChipWidth: CGFloat,
    toastVisible: Bool,
    topTrailingReserved: CGFloat = 0
  ) -> Result {
    let fullMaxWidth = max(0, viewportSize.width - inset * 2)
    let topLeftMaxWidth =
      topTrailingReserved > 0
      ? max(0, viewportSize.width - inset - topTrailingReserved)
      : fullMaxWidth
    let blMaxWidthWithToast = max(0, viewportSize.width - inset - toastReservedTrailing)
    let blMaxWidth = toastVisible ? blMaxWidthWithToast : fullMaxWidth
    let minNeed = min(estimatedChipWidth, minReadableWidth)

    if pointer.y > avoidanceBandHeight {
      if toastVisible && blMaxWidthWithToast < minNeed {
        return Result(corner: .topLeft, maxWidth: topLeftMaxWidth)
      }
      return Result(corner: .bottomLeft, maxWidth: blMaxWidth)
    }

    let leftAvailable = max(0, pointer.x - inset - avoidanceMarginX)
    let rightAvailable = max(0, viewportSize.width - inset - pointer.x - avoidanceMarginX)
    let effectiveBLCap = min(blMaxWidth, leftAvailable)

    if estimatedChipWidth <= effectiveBLCap {
      return Result(corner: .bottomLeft, maxWidth: blMaxWidth)
    }
    if effectiveBLCap >= minNeed && (toastVisible || effectiveBLCap >= rightAvailable) {
      return Result(corner: .bottomLeft, maxWidth: effectiveBLCap)
    }
    if !toastVisible && rightAvailable >= minNeed {
      let rightCap = min(fullMaxWidth, rightAvailable)
      let width = estimatedChipWidth <= rightCap ? estimatedChipWidth : rightCap
      return Result(corner: .bottomRight, maxWidth: width)
    }
    return Result(corner: .topLeft, maxWidth: topLeftMaxWidth)
  }
}
