import SwiftUI

/// `/` 補完の配置（画面ルート座標）。ドラフトはカード直下へ下向きに、ストリームは入力欄の直上へ上向きに出し、
/// 残りの高さで縮める。残りの高さが最小値に満たない窓では配置しない（`make` が `nil`）。
struct HarnessSlashPopupPlacement: Equatable {
  /// 補完を収める枠。補完は枠の `alignment` 側へ寄せる。
  let frame: CGRect
  let alignment: Alignment
  let maxHeight: CGFloat

  /// - Parameters:
  ///   - input: 補完の基準矩形（ドラフトはカード外枠、ストリームは入力欄）。
  ///   - screenHeight: 画面ルートの高さ。
  ///   - opensBelow: 基準矩形の下へ開くか（ドラフト）。
  @MainActor
  static func make(input: CGRect, screenHeight: CGFloat, opensBelow: Bool) -> Self? {
    let gap = Theme.Space.note
    if opensBelow {
      let inset = Theme.Stroke.hairline
      let available = screenHeight - input.maxY - gap - Theme.Space.beat
      guard let maxHeight = clampedHeight(available: available) else { return nil }
      return Self(
        frame: CGRect(
          x: input.minX + inset, y: input.maxY + gap,
          width: max(0, input.width - inset * 2), height: maxHeight),
        alignment: .topLeading, maxHeight: maxHeight)
    }
    let available = input.minY - gap - Theme.Space.step
    guard let maxHeight = clampedHeight(available: available) else { return nil }
    return Self(
      frame: CGRect(
        x: input.minX, y: input.minY - gap - maxHeight, width: input.width, height: maxHeight),
      alignment: .bottom, maxHeight: maxHeight)
  }

  @MainActor
  private static func clampedHeight(available: CGFloat) -> CGFloat? {
    guard available >= Theme.Layout.harnessSlashMinDisplayHeight else { return nil }
    return min(Theme.Layout.harnessSlashMaxHeight, available)
  }
}
