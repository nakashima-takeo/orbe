import SwiftUI

struct HarnessSlashPopupPlacement: Equatable {
  let frame: CGRect
  let alignment: Alignment
  let maxHeight: CGFloat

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
