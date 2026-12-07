import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// 1 行に左から部品を置く（縦の範囲 `top`〜`top + height` の中央に揃える）。右端 `right` を越える部品は置かない——字は末尾を
/// 省いて入るだけ置き、ほかの部品は全部が入らなければ置かない。一度入らなかったら、その行の残りは置かない。
@MainActor
struct Strip {
  let top: CGFloat
  let height: CGFloat
  let right: CGFloat
  var x: CGFloat = 0
  var elements: [ZoneElement] = []
  /// 入らない部品があった（残りは置かない）。
  private(set) var full = false

  init(top: CGFloat, height: CGFloat, right: CGFloat, x: CGFloat = 0) {
    self.top = top
    self.height = height
    self.right = right
    self.x = x
  }

  var mid: CGFloat { top + height / 2 }

  /// 区切りの縦線（幅 1・高さ 16）と左右の空き 6 の幅。
  static let separatorWidth = Theme.Stroke.hairline + Theme.Space.note * 2

  mutating func gap(_ width: CGFloat) {
    if !full { x += width }
  }

  /// 幅 `width` の部品が入るなら x を返して進める。入らなければ行を閉じて nil。
  mutating func take(_ width: CGFloat) -> CGFloat? {
    guard !full, x + width <= right + 0.5 else {
      full = true
      return nil
    }
    defer { x += width }
    return x
  }

  /// 字（入らなければ末尾を省く）。置いた矩形を返す。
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

  /// 状態の札（`.pill`。高さ 20・左右 9・丸・mono 11 semibold・字の前に直径 6 の点を置き、点と字の間 6）: 色は open なら
  /// success、下書きなら弱い色で、字と点はその色、地はその色の .17。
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

  /// 頭文字の丸（`.av`。16・地 editorGhost・字 primary の sans 9 semibold）。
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

  /// ブランチの札（`.bch`。高さ 22・左右 8・角丸 6・地 ink .07・字 primary・字の前に印 12 muted を置き、印と字の間 5）。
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

  /// 手元のブランチと PR のブランチとのずれ（`.okt`。印と字の間 5）: 一致は success の字とチェックマーク、ほかは注意の色と警告の印。
  /// 1 行に収まると判定したずれの文は省かずそのまま置く。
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

  /// 区切りの縦線（上のバーの区切り `EditorBarSeparator` と同じ。幅 1・高さ 16・ink .15・左右に 6）。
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

  /// 字のボタンの幅（左右 7・字 11.5、字の後ろに印 14 を置くときは字と印の間 5）。
  static func buttonWidth(_ title: String, trailing: Bool) -> CGFloat {
    Size.editorTextButtonPadX * 2 + PrCommentStyle.width(title, Fonts.editorTextButton)
      + (trailing ? Size.editorTextButtonGap + Size.editorTextButtonGlyph : 0)
  }

  /// 字のボタン（`EditorTextButton` と同じ形——高さ 22・左右 7・角丸 6・字 11.5）。素の姿は地なしで字 textSecondary、ホバー
  /// `lit` で地 ink .08 と字 primary。地つき `filled` は地 ink .08 と字 primary、ホバーで地 ink .12。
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

  /// 字を `x` に置く（縦は行の中央）。
  mutating func label(_ string: String, _ font: NSFont, _ color: NSColor, x: CGFloat) {
    elements.append(
      .text(
        ZoneTextLine(
          origin: CGPoint(x: x, y: PrCommentStyle.baseline(top: top, height: height, font: font)),
          runs: [ZoneTextRun(string, font: font, color: color)])))
  }
}

/// 概要の絵に置く印の画像。テキスト面は、前に描いたのと同じ参照の画像なら描き直さずに使い回すので、同じ見た目には同じ
/// 参照を渡す。色はテキスト面が描くときに今の外観の色へ解決する。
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

  /// 「状態」の印（13）——印と色の組ごとに 1 つ。
  static func status(_ glyph: EditorGlyphs.Glyph, _ name: String, _ color: NSColor) -> NSImage {
    if let image = status[name] { return image }
    let image = image(glyph, Size.editorPrStatusGlyph, color)
    status[name] = image
    return image
  }
}
