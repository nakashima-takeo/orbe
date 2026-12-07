import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// 見出しの右側の部品列——幅の見積もりと配置の両方を 1 つの列から導く。
struct DiffHeaderTrailing {
  enum Item {
    case divider
    case unresolved(String)
    case button(
      DiffHeaderControl, title: String, glyph: DiffHeaderGlyphs.Set?, keyCap: String?,
      enabled: Bool)
  }

  let alignRight: Bool
  let items: [Item]
}

extension DiffHeaderRow {
  func trailingItems(for value: DiffHeaderValue) -> DiffHeaderTrailing {
    let header = value.header
    guard value.isPullRequest else {
      return DiffHeaderTrailing(
        alignRight: false,
        items: [
          .divider,
          .button(
            .openFile, title: L10n.string(.editorScmOpenFile, language),
            glyph: DiffHeaderGlyphs.openFile, keyCap: nil, enabled: header.canOpenFile),
        ])
    }
    var items: [DiffHeaderTrailing.Item] = []
    if value.unresolvedCount > 0 {
      items.append(
        .unresolved(L10n.format(.editorPrHeaderUnresolved, language, value.unresolvedCount)))
    }
    if let viewed = header.viewed {
      items.append(
        .button(
          .viewed,
          title: L10n.string(viewed ? .editorPrUnmarkViewed : .editorPrMarkViewed, language),
          glyph: nil, keyCap: value.navigation == .path ? nil : "v", enabled: true))
    }
    items.append(
      .button(
        .openFile, title: L10n.string(.editorPrOpenFile, language),
        glyph: DiffHeaderGlyphs.openExternal, keyCap: nil, enabled: header.canOpenFile))
    return DiffHeaderTrailing(alignRight: true, items: items)
  }

  func trailingWidth(_ trailing: DiffHeaderTrailing) -> CGFloat {
    guard !trailing.items.isEmpty else { return 0 }
    return trailing.items.map(Self.itemWidth).reduce(0, +)
      + CGFloat(trailing.items.count - 1) * Size.editorDiffHeaderGap
  }

  mutating func place(_ trailing: DiffHeaderTrailing, right: CGFloat) {
    guard !trailing.items.isEmpty else { return }
    let gap = Size.editorDiffHeaderGap
    let needed = trailingWidth(trailing)
    x = trailing.alignRight ? max(x + gap, right - needed) : x + gap
    for (index, item) in trailing.items.enumerated() {
      if index > 0 { x += gap }
      switch item {
      case .divider: divider()
      case .unresolved(let text): unresolved(text)
      case .button(let control, let title, let glyph, let keyCap, let enabled):
        textButton(control, title, glyph: glyph, keyCap: keyCap, enabled: enabled)
      }
    }
  }

  private mutating func unresolved(_ text: String) {
    let side = Size.editorDiffHeaderUnresolvedGlyph
    elements.append(
      .image(
        ZoneImage(
          frame: CGRect(x: x, y: mid - side / 2, width: side, height: side),
          image: DiffHeaderGlyphs.unresolvedComment)))
    x += side + Size.editorDiffHeaderUnresolvedGap
    label(text, Fonts.editorPrCount, Ink.editorWaiting, x: x)
    x += DiffHeaderPicture.width(text, Fonts.editorPrCount)
  }

  private static func itemWidth(_ item: DiffHeaderTrailing.Item) -> CGFloat {
    switch item {
    case .divider:
      Size.editorDiffHeaderDividerInset * 2 + Theme.Stroke.hairline
    case .unresolved(let text):
      Size.editorDiffHeaderUnresolvedGlyph + Size.editorDiffHeaderUnresolvedGap
        + DiffHeaderPicture.width(text, Fonts.editorPrCount)
    case .button(_, let title, let glyph, let keyCap, _):
      buttonWidth(title, glyph: glyph != nil, keyCap: keyCap)
    }
  }
}
