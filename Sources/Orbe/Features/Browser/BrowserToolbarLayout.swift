import SwiftUI

private enum BrowserToolbarRole {
  case fixed
  case optionalButton
  case url
  case peekPill
}

private struct BrowserToolbarRoleKey: LayoutValueKey {
  static let defaultValue: BrowserToolbarRole = .fixed
}

extension View {
  /// ツールバーの URL 欄スロットとして登録する。
  func browserToolbarURL() -> some View {
    layoutValue(key: BrowserToolbarRoleKey.self, value: .url)
  }

  /// ツールバーの狭幅退避可能な補助ボタン（Console 等）として登録する。
  func browserToolbarOptionalButton() -> some View {
    frame(
      minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity,
      alignment: .center
    )
    .clipped()
    .contentShape(Rectangle())
    .layoutValue(key: BrowserToolbarRoleKey.self, value: .optionalButton)
  }

  /// ツールバーの全面めくり案内ピルとして登録する。狭幅で幅 0 を提案された際に 0×0 へ畳む契約を内包する。
  func browserToolbarPeekPill() -> some View {
    frame(
      minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity,
      alignment: .leading
    )
    .clipped()
    .contentShape(Rectangle())
    .layoutValue(key: BrowserToolbarRoleKey.self, value: .peekPill)
  }
}

/// サイドバー・戻る・進む・再読込・全面切替・`⋯` の主要 6 ボタンを優先確保し、残余幅へ URL 欄を配る単一ツリー 1 パス配置。
/// - URL 編集中（`isEditingURL == true`）は URL 欄以外の全ボタン・ピルを 0×0 へ畳み、URL 欄を横いっぱいへ展開する。
/// - 非編集中で狭幅のときは 全面 Peek ピル → Console ボタン → URL 欄縮小 の順で縮退する。
/// - 単一ビューツリーを保つことで `BrowserInlineTextField` の構造的アイデンティティと `⌥` 全面めくり中の IME 変換を守る。
struct BrowserToolbarLayout: Layout {
  let spacing: CGFloat
  let urlMarginX: CGFloat
  let urlPeekMinWidth: CGFloat
  var urlConsoleMinWidth: CGFloat = Theme.Layout.browserURLConsoleMinWidth
  var isEditingURL = false

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let height =
      subviews
      .filter { $0[BrowserToolbarRoleKey.self] != .url }
      .map { $0.sizeThatFits(.unspecified).height }
      .max() ?? Theme.Layout.browserURLHeight
    guard let proposedWidth = proposal.width, proposedWidth.isFinite else {
      let widths = subviews.map { subview -> CGFloat in
        if subview[BrowserToolbarRoleKey.self] == .url {
          return urlPeekMinWidth + urlMarginX * 2
        }
        return subview.sizeThatFits(.unspecified).width
      }
      let total = widths.reduce(0, +) + spacing * CGFloat(max(0, widths.count - 1))
      return CGSize(width: total, height: proposal.height ?? height)
    }
    return CGSize(width: proposedWidth, height: proposal.height ?? height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let roles = subviews.map { $0[BrowserToolbarRoleKey.self] }
    if isEditingURL {
      placeEditingURL(in: bounds, subviews: subviews, roles: roles)
      return
    }
    let widths = resolveWidths(subviews: subviews, roles: roles, available: bounds.width)
    var x = bounds.minX
    for (index, subview) in subviews.enumerated() {
      let width = widths[index]
      switch roles[index] {
      case .fixed:
        subview.place(
          at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
          proposal: ProposedViewSize(width: width, height: bounds.height))
        x += width + spacing
      case .url:
        if width > 0 {
          x += urlMarginX
          subview.place(
            at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
            proposal: ProposedViewSize(width: width, height: bounds.height))
          x += width + urlMarginX + spacing
        } else {
          subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: .zero)
        }
      case .optionalButton, .peekPill:
        if width > 0 {
          subview.place(
            at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
            proposal: ProposedViewSize(width: width, height: bounds.height))
          x += width + spacing
        } else {
          subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: .zero)
        }
      }
    }
  }

  private func placeEditingURL(in bounds: CGRect, subviews: Subviews, roles: [BrowserToolbarRole]) {
    for (index, subview) in subviews.enumerated() {
      if roles[index] == .url {
        subview.place(
          at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
          proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
      } else {
        subview.place(
          at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .zero)
      }
    }
  }

  private func resolveWidths(
    subviews: Subviews, roles: [BrowserToolbarRole], available: CGFloat
  ) -> [CGFloat] {
    let ideals = zip(subviews, roles).map { subview, role in
      role == .url ? CGFloat(0) : subview.sizeThatFits(.unspecified).width
    }
    var widths = Array(repeating: CGFloat(0), count: subviews.count)
    var fixedTotal: CGFloat = 0
    var fixedCount = 0
    var urlIndex: Int?
    var pillIndex: Int?
    var optionalIndex: Int?
    for (index, role) in roles.enumerated() {
      switch role {
      case .fixed:
        widths[index] = ideals[index]
        fixedTotal += ideals[index]
        fixedCount += 1
      case .url:
        urlIndex = index
      case .peekPill:
        pillIndex = index
      case .optionalButton:
        optionalIndex = index
      }
    }
    guard let urlIndex else { return widths }
    let baseGaps = spacing * CGFloat(fixedCount)
    let marginTotal = urlMarginX * 2
    let optWidth = optionalIndex.map { ideals[$0] } ?? 0
    let pillWidth = pillIndex.map { ideals[$0] } ?? 0

    if let pillIndex, pillWidth > 0 {
      let extraOpt = optionalIndex != nil && optWidth > 0 ? optWidth + spacing : 0
      let urlWithBoth =
        available - fixedTotal - marginTotal - baseGaps - (pillWidth + spacing) - extraOpt
      if urlWithBoth >= urlPeekMinWidth {
        widths[pillIndex] = pillWidth
        if let optionalIndex, optWidth > 0 { widths[optionalIndex] = optWidth }
        widths[urlIndex] = urlWithBoth
        return widths
      }
    }
    if let optionalIndex, optWidth > 0 {
      let urlWithOptional = available - fixedTotal - marginTotal - baseGaps - (optWidth + spacing)
      if urlWithOptional >= urlConsoleMinWidth {
        widths[optionalIndex] = optWidth
        widths[urlIndex] = urlWithOptional
        return widths
      }
    }
    widths[urlIndex] = max(0, available - fixedTotal - marginTotal - baseGaps)
    return widths
  }
}
