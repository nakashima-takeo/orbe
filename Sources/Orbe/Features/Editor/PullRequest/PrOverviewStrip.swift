import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

@MainActor
struct Strip {
  let top: CGFloat
  let height: CGFloat
  let right: CGFloat
  var x: CGFloat = 0
  var elements: [ZoneElement] = []
  private(set) var full = false

  init(top: CGFloat, height: CGFloat, right: CGFloat, x: CGFloat = 0) {
    self.top = top
    self.height = height
    self.right = right
    self.x = x
  }

  var mid: CGFloat { top + height / 2 }

  static let separatorWidth = Theme.Stroke.hairline + Theme.Space.note * 2

  mutating func gap(_ width: CGFloat) {
    if !full { x += width }
  }

  mutating func take(_ width: CGFloat) -> CGFloat? {
    guard !full, x + width <= right + 0.5 else {
      full = true
      return nil
    }
    defer { x += width }
    return x
  }

  @discardableResult
  mutating func text(_ string: String, _ font: NSFont, _ color: NSColor) -> CGRect? {
    guard !full, !string.isEmpty else { return nil }
    let fitted = PrCommentPicture.truncated(string, font: font, width: right - x)
    guard !fitted.isEmpty, fitted != "…" || string == "…" else {
      full = true
      return nil
    }
    let width = PrCommentStyle.width(fitted, font)
    let rect = CGRect(x: x, y: top, width: width, height: height)
    elements.append(
      .text(
        ZoneTextLine(
          origin: CGPoint(x: x, y: PrCommentStyle.baseline(top: top, height: height, font: font)),
          runs: [ZoneTextRun(fitted, font: font, color: color)])))
    x += width
    if fitted != string { full = true }
    return rect
  }

  mutating func glyph(_ image: NSImage, size: CGFloat) {
    guard let left = take(size) else { return }
    elements.append(
      .image(
        ZoneImage(
          frame: CGRect(x: left, y: mid - size / 2, width: size, height: size), image: image)))
  }

  mutating func pill(isDraft: Bool, _ l10n: LocalizationStore) {
    let color = isDraft ? Ink.editorMuted : Ink.success
    let title = l10n.string(isDraft ? .editorPrDraftState : .editorPrOpenState)
    let font = Fonts.editorPrOverviewPill
    let dot = Size.editorPrPillDot
    let pad = Size.editorPrPillPadX
    let width = pad * 2 + dot + Size.editorPrPillDotGap + PrCommentStyle.width(title, font)
    let pillHeight = Size.editorPrPill
    guard let left = take(width) else { return }
    let rect = CGRect(x: left, y: mid - pillHeight / 2, width: width, height: pillHeight)
    elements.append(
      .box(
        ZoneBox(
          frame: rect, radius: .init(pillHeight / 2),
          fill: color.withAlphaComponent(Theme.Opacity.editorPrPillGround))))
    elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: left + pad, y: mid - dot / 2, width: dot, height: dot),
          radius: .init(dot / 2), fill: color)))
    label(title, font, color, x: left + pad + dot + Size.editorPrPillDotGap)
  }

  mutating func avatar(
    _ name: String?, side: CGFloat = Size.editorPrAvatar, font: NSFont = Fonts.editorPrAvatar
  ) {
    guard let left = take(side) else { return }
    let rect = CGRect(x: left, y: mid - side / 2, width: side, height: side)
    elements.append(.box(ZoneBox(frame: rect, radius: .init(side / 2), fill: Ink.editorGhost)))
    let initials = PrCommentPicture.initials(name)
    label(
      initials, font, Ink.textPrimary,
      x: rect.midX - PrCommentStyle.width(initials, font) / 2)
  }

  mutating func chip(_ name: String, glyph: NSImage?) {
    let font = Fonts.editorPrOverviewMeta
    let pad = Size.editorPrBranchChipPadX
    let side = Size.editorPrOverviewGlyph
    let glyphWidth = glyph == nil ? 0 : side + Size.editorPrOverviewChipGlyphGap
    let width = pad * 2 + glyphWidth + PrCommentStyle.width(name, font)
    let chipHeight = Size.editorPrBranchChip
    guard let left = take(width) else { return }
    elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: left, y: mid - chipHeight / 2, width: width, height: chipHeight),
          radius: .init(Size.editorPrBranchChipRadius),
          fill: EditorStyle.fill(Theme.Opacity.editorPrBranchChip))))
    if let glyph {
      elements.append(
        .image(
          ZoneImage(
            frame: CGRect(x: left + pad, y: mid - side / 2, width: side, height: side),
            image: glyph)))
    }
    label(name, font, Ink.textPrimary, x: left + pad + glyphWidth)
  }

  mutating func driftNote(_ text: String, inSync: Bool) {
    let side = Size.editorPrOverviewGlyph
    let font = Fonts.editorPrOverviewMeta
    let color = inSync ? Ink.success : Ink.editorCaution
    let width = side + Size.editorPrOverviewChipGlyphGap + PrCommentStyle.width(text, font)
    guard let left = take(width) else { return }
    elements.append(
      .image(
        ZoneImage(
          frame: CGRect(x: left, y: mid - side / 2, width: side, height: side),
          image: inSync ? PrOverviewGlyphs.inSync : PrOverviewGlyphs.caution)))
    label(text, font, color, x: left + side + Size.editorPrOverviewChipGlyphGap)
  }

  mutating func separator() {
    guard let left = take(Self.separatorWidth) else { return }
    let lineHeight = Size.editorBarSeparator
    elements.append(
      .box(
        ZoneBox(
          frame: CGRect(
            x: left + Theme.Space.note, y: mid - lineHeight / 2, width: Theme.Stroke.hairline,
            height: lineHeight),
          fill: EditorStyle.hairline(Theme.Opacity.editorBarSeparator))))
  }

  static func buttonWidth(_ title: String, trailing: Bool) -> CGFloat {
    Size.editorTextButtonPadX * 2 + PrCommentStyle.width(title, Fonts.editorTextButton)
      + (trailing ? Size.editorTextButtonGap + Size.editorTextButtonGlyph : 0)
  }

  mutating func button(
    _ control: PrOverviewControl, _ title: String, trailing: (normal: NSImage, lit: NSImage)?,
    filled: Bool, lit: Bool
  ) {
    let width = Self.buttonWidth(title, trailing: trailing != nil)
    guard let left = take(width) else { return }
    let buttonHeight = Size.editorTextButton
    let rect = CGRect(x: left, y: mid - buttonHeight / 2, width: width, height: buttonHeight)
    let ground: Double? =
      switch (filled, lit) {
      case (false, false): nil
      case (false, true), (true, false): Theme.Opacity.editorTextButtonFill
      case (true, true): Theme.Opacity.editorTextButtonFillHover
      }
    if let ground {
      elements.append(
        .box(
          ZoneBox(
            frame: rect, radius: .init(Size.editorTextButtonRadius),
            fill: Ink.surfaceInk.withAlphaComponent(ground))))
    }
    let font = Fonts.editorTextButton
    let primary = filled || lit
    label(
      title, font, primary ? Ink.textPrimary : Ink.textSecondary,
      x: left + Size.editorTextButtonPadX)
    if let trailing {
      let side = Size.editorTextButtonGlyph
      elements.append(
        .image(
          ZoneImage(
            frame: CGRect(
              x: rect.maxX - Size.editorTextButtonPadX - side, y: mid - side / 2, width: side,
              height: side),
            image: primary ? trailing.lit : trailing.normal)))
    }
    elements.append(.button(ZoneButton(id: control, frame: rect)))
  }

  mutating func label(_ string: String, _ font: NSFont, _ color: NSColor, x: CGFloat) {
    elements.append(
      .text(
        ZoneTextLine(
          origin: CGPoint(x: x, y: PrCommentStyle.baseline(top: top, height: height, font: font)),
          runs: [ZoneTextRun(string, font: font, color: color)])))
  }
}

@MainActor
enum PrOverviewGlyphs {
  private static func image(_ glyph: EditorGlyphs.Glyph, _ size: CGFloat, _ color: NSColor)
    -> NSImage
  {
    EditorGlyphs.image(glyph, size: size, color: color)
  }

  static let branch = image(EditorGlyphs.prBranch, Size.editorPrOverviewGlyph, Ink.editorMuted)
  static let arrow = image(EditorGlyphs.arrowRight, Size.editorPrOverviewGlyph, Ink.editorMuted)
  static let inSync = image(EditorGlyphs.checkedOut, Size.editorPrOverviewGlyph, Ink.success)
  static let caution = image(EditorGlyphs.warning, Size.editorPrOverviewGlyph, Ink.editorCaution)
  static let chevronDown = (
    normal: image(EditorGlyphs.chevronDown, Size.editorTextButtonGlyph, Ink.textSecondary),
    lit: image(EditorGlyphs.chevronDown, Size.editorTextButtonGlyph, Ink.textPrimary)
  )

  private static var status: [String: NSImage] = [:]

  static func status(_ glyph: EditorGlyphs.Glyph, _ name: String, _ color: NSColor) -> NSImage {
    if let image = status[name] { return image }
    let image = image(glyph, Size.editorPrStatusGlyph, color)
    status[name] = image
    return image
  }
}
