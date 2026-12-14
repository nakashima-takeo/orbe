import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// 見出しのアイコンボタンの見た目種別。
enum DiffHeaderIconKind {
  case neutral(DiffHeaderGlyphs.Set)
  case stage
  case discard
  case stagedToggle
}

/// 見出しの右側の部品列——幅の見積もりと配置の両方を 1 つの列から導く。
struct DiffHeaderTrailing {
  enum Item {
    case divider(inset: CGFloat)
    case unresolved(String)
    case button(
      DiffHeaderControl, title: String, glyph: DiffHeaderGlyphs.Set?, keyCap: String?,
      enabled: Bool)
    case progressRing(DiffStageProgress)
    case iconButton(DiffHeaderControl, kind: DiffHeaderIconKind, enabled: Bool)
  }

  let alignRight: Bool
  let gap: CGFloat
  let items: [Item]
}

extension DiffHeaderRow {
  func trailingItems(for value: DiffHeaderValue) -> DiffHeaderTrailing {
    guard value.isPullRequest else { return changesTrailingItems(for: value) }
    let header = value.header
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
    return DiffHeaderTrailing(alignRight: true, gap: Size.editorDiffHeaderGap, items: items)
  }

  private func changesTrailingItems(for value: DiffHeaderValue) -> DiffHeaderTrailing {
    var stageItems: [DiffHeaderTrailing.Item] = []
    switch value.stageState {
    case .staged:
      stageItems.append(.iconButton(.unstageFile, kind: .stagedToggle, enabled: true))
    case .partial(let progress, let canStage):
      if let progress, DiffHeaderGlyphs.progressRing(for: progress) != nil {
        stageItems.append(.progressRing(progress))
      }
      stageItems.append(
        .iconButton(.unstageFile, kind: .neutral(DiffHeaderGlyphs.headerStageMinus), enabled: true))
      if canStage {
        stageItems.append(.iconButton(.stageFile, kind: .stage, enabled: true))
      }
    case .unstaged(let canStage, let canDiscard):
      if canDiscard {
        stageItems.append(.iconButton(.discardFile, kind: .discard, enabled: true))
      }
      if canStage {
        stageItems.append(.iconButton(.stageFile, kind: .stage, enabled: true))
      }
    case nil:
      break
    }
    var items = stageItems
    if !stageItems.isEmpty {
      items.append(.divider(inset: Size.editorDiffHeaderActionDividerInset))
    }
    items.append(
      .iconButton(
        .openFile, kind: .neutral(DiffHeaderGlyphs.headerOpenExternal),
        enabled: value.header.canOpenFile))
    return DiffHeaderTrailing(alignRight: true, gap: Size.editorDiffHeaderActionGap, items: items)
  }

  func trailingWidth(_ trailing: DiffHeaderTrailing) -> CGFloat {
    guard !trailing.items.isEmpty else { return 0 }
    return trailing.items.map(Self.itemWidth).reduce(0, +)
      + CGFloat(trailing.items.count - 1) * trailing.gap
  }

  mutating func place(_ trailing: DiffHeaderTrailing, right: CGFloat) {
    guard !trailing.items.isEmpty else { return }
    let leadingGap = Size.editorDiffHeaderGap
    let needed = trailingWidth(trailing)
    x = trailing.alignRight ? max(x + leadingGap, right - needed) : x + leadingGap
    for (index, item) in trailing.items.enumerated() {
      if index > 0 { x += trailing.gap }
      switch item {
      case .divider(let inset): divider(inset: inset)
      case .unresolved(let text): unresolved(text)
      case .button(let control, let title, let glyph, let keyCap, let enabled):
        textButton(control, title, glyph: glyph, keyCap: keyCap, enabled: enabled)
      case .progressRing(let progress): progressRing(progress)
      case .iconButton(let control, let kind, let enabled):
        iconButton(control, kind: kind, enabled: enabled)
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

  private mutating func progressRing(_ progress: DiffStageProgress) {
    let box = Size.editorDiffHeaderProgressBox
    let ring = Size.editorDiffHeaderProgressSize
    if let image = DiffHeaderGlyphs.progressRing(for: progress) {
      let frame = CGRect(x: x + (box - ring) / 2, y: mid - ring / 2, width: ring, height: ring)
      elements.append(.image(ZoneImage(frame: frame, image: image)))
    }
    x += box + Size.editorDiffHeaderProgressTrailing
  }

  private mutating func iconButton(
    _ control: DiffHeaderControl, kind: DiffHeaderIconKind, enabled: Bool
  ) {
    let width = Size.editorDiffHeaderIconButtonWidth
    let height = Size.editorDiffHeaderIconButtonHeight
    let rect = CGRect(x: x, y: mid - height / 2, width: width, height: height)
    let lit = enabled && hovered == control
    let look = Self.iconButtonLook(kind: kind, enabled: enabled, lit: lit)
    if look.fill != nil || look.stroke != nil {
      elements.append(
        .box(
          ZoneBox(
            frame: rect, radius: .init(Size.editorDiffHeaderIconButtonRadius),
            fill: look.fill, stroke: look.stroke)))
    }
    let glyph = Size.editorDiffHeaderIconGlyph
    elements.append(
      .image(
        ZoneImage(
          frame: CGRect(
            x: rect.midX - glyph / 2, y: rect.midY - glyph / 2, width: glyph, height: glyph),
          image: look.image)))
    if enabled { elements.append(.button(ZoneButton(id: control, frame: rect))) }
    x += width
  }

  private struct IconButtonLook {
    let fill: NSColor?
    let stroke: ZoneBox.Stroke?
    let image: NSImage
  }

  private static func iconButtonLook(kind: DiffHeaderIconKind, enabled: Bool, lit: Bool)
    -> IconButtonLook
  {
    switch kind {
    case .neutral(let set):
      let fill = lit ? Ink.editorDiffHeaderButtonHover : nil
      let image = enabled ? (lit ? set.lit : set.normal) : set.disabled
      return IconButtonLook(fill: fill, stroke: nil, image: image)
    case .stage:
      let fill = lit ? Ink.editorDiffHeaderStageHover : Ink.editorDiffHeaderStageFill
      let image = lit ? DiffHeaderGlyphs.headerStagePlusLit : DiffHeaderGlyphs.headerStagePlus
      return IconButtonLook(fill: fill, stroke: nil, image: image)
    case .discard:
      let fill = lit ? Ink.editorDiffHeaderDiscardHover : nil
      let image = lit ? DiffHeaderGlyphs.headerDiscardLit : DiffHeaderGlyphs.headerDiscard
      return IconButtonLook(fill: fill, stroke: nil, image: image)
    case .stagedToggle:
      let fill = lit ? Ink.editorDiffHeaderStageHover : Ink.accentPrimary
      let stroke =
        lit
        ? ZoneBox.Stroke(color: Ink.editorDiffHeaderStagedHoverBorder, width: Theme.Stroke.hairline)
        : nil
      let image = lit ? DiffHeaderGlyphs.headerStagedMinusLit : DiffHeaderGlyphs.headerStagedCheck
      return IconButtonLook(fill: fill, stroke: stroke, image: image)
    }
  }

  private static func itemWidth(_ item: DiffHeaderTrailing.Item) -> CGFloat {
    switch item {
    case .divider(let inset):
      inset * 2 + Theme.Stroke.hairline
    case .unresolved(let text):
      Size.editorDiffHeaderUnresolvedGlyph + Size.editorDiffHeaderUnresolvedGap
        + DiffHeaderPicture.width(text, Fonts.editorPrCount)
    case .button(_, let title, let glyph, let keyCap, _):
      buttonWidth(title, glyph: glyph != nil, keyCap: keyCap)
    case .progressRing:
      Size.editorDiffHeaderProgressBox + Size.editorDiffHeaderProgressTrailing
    case .iconButton:
      Size.editorDiffHeaderIconButtonWidth
    }
  }
}
