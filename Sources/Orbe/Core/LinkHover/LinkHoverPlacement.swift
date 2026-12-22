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
  static let minReadableWidth: CGFloat = 280
  /// チップ本体の想定高（`codeSmall` 1 行＋上下余白＋枠線に安全余裕を加えた値）。上端帯の非モーダル札との重なり判定に使う。
  static let estimatedChipHeight: CGFloat = 32
  static let horizontalChrome: CGFloat = paddingHorizontal * 2 + Theme.Stroke.hairline * 2 + 2

  /// ポインタ座標・ビューポート寸法・推定チップ幅・下端右側占有幅・上端右側占有幅から配置隅と許容幅を決める。
  static func resolve(
    pointer: NSPoint,
    viewportSize: CGSize,
    estimatedChipWidth: CGFloat,
    bottomTrailingReserved: CGFloat = 0,
    topTrailingReserved: CGFloat = 0
  ) -> Result {
    let fullMaxWidth = max(0, viewportSize.width - inset * 2)
    let topLeftMaxWidth =
      topTrailingReserved > 0
      ? max(0, viewportSize.width - inset - topTrailingReserved)
      : fullMaxWidth
    let bottomTrailingBlocked = bottomTrailingReserved > 0
    let blMaxWidthWithBottomTrailing = max(0, viewportSize.width - inset - bottomTrailingReserved)
    let blMaxWidth = bottomTrailingBlocked ? blMaxWidthWithBottomTrailing : fullMaxWidth
    let minNeed = min(estimatedChipWidth, minReadableWidth)

    if pointer.y > avoidanceBandHeight {
      if bottomTrailingBlocked && blMaxWidthWithBottomTrailing < minNeed {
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
    if effectiveBLCap >= minNeed && (bottomTrailingBlocked || effectiveBLCap >= rightAvailable) {
      return Result(corner: .bottomLeft, maxWidth: effectiveBLCap)
    }
    if !bottomTrailingBlocked && rightAvailable >= minNeed {
      let rightCap = min(fullMaxWidth, rightAvailable)
      let width = estimatedChipWidth <= rightCap ? estimatedChipWidth : rightCap
      return Result(corner: .bottomRight, maxWidth: width)
    }
    return Result(corner: .topLeft, maxWidth: topLeftMaxWidth)
  }
}
