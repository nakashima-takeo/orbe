import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// 見出しの戻りボタンとテキストボタンの描画。
extension DiffHeaderRow {
  mutating func backButton(_ back: DiffHeaderNavigation.Back) {
    switch back {
    case .list:
      textButton(
        .back, L10n.string(.editorDiffBack, language), glyph: DiffHeaderGlyphs.back, keyCap: nil,
        enabled: true, padX: Size.editorDiffHeaderBackPadX)
    case .overview:
      textButton(
        .back, L10n.string(.editorPrOverview, language), glyph: DiffHeaderGlyphs.backOverview,
        keyCap: nil, enabled: true, padX: Size.editorDiffHeaderBackPadX)
    case .commit(let shortSha):
      commitBackButton(shortSha)
    }
  }

  /// コミット個別の戻りボタン（アイコンなし・`<shortSha>` mono ＋ `" "` ＋ 「一覧」sans）。
  private mutating func commitBackButton(_ shortSha: String) {
    let padX = Size.editorDiffHeaderBackPadX
    let shaFont = Fonts.editorDiffHeaderBackSha
    let labelFont = Fonts.editorTextButton
    let suffix = " " + L10n.string(.editorDiffBack, language)
    let width =
      padX * 2 + DiffHeaderPicture.width(shortSha, shaFont)
      + DiffHeaderPicture.width(suffix, labelFont)
    let height = Size.editorTextButton
    let rect = CGRect(x: x, y: mid - height / 2, width: width, height: height)
    let lit = hovered == .back
    if lit {
      elements.append(
        .box(
          ZoneBox(
            frame: rect, radius: .init(Size.editorTextButtonRadius),
            fill: Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorTextButtonFill))))
    }
    let ink = lit ? Ink.textPrimary : Ink.textSecondary
    let baseline = PrCommentStyle.baseline(top: rect.minY, height: height, font: labelFont)
    elements.append(
      .text(
        ZoneTextLine(
          origin: CGPoint(x: rect.minX + padX, y: baseline),
          runs: [
            ZoneTextRun(shortSha, font: shaFont, color: ink),
            ZoneTextRun(suffix, font: labelFont, color: ink),
          ])))
    elements.append(.button(ZoneButton(id: DiffHeaderControl.back, frame: rect)))
    x += width
  }

  /// テキストボタン（エディター面の `EditorTextButton` と同じ形——高さ 22・左右の余白 7・角丸 6・フォントサイズ 11.5。前にアイコン 14 と間隔 5、後ろに
  /// 間隔 11 とキーキャップ）。ホバーで `surfaceInk` の α .08 の背景と primary の文字色。無効状態は全体を薄め、ヒット領域を置かない。
  mutating func textButton(
    _ control: DiffHeaderControl, _ title: String, glyph: DiffHeaderGlyphs.Set?, keyCap: String?,
    enabled: Bool, padX: CGFloat = Size.editorTextButtonPadX
  ) {
    let width = Self.buttonWidth(title, glyph: glyph != nil, keyCap: keyCap, padX: padX)
    let height = Size.editorTextButton
    let rect = CGRect(x: x, y: mid - height / 2, width: width, height: height)
    let lit = enabled && hovered == control
    if lit {
      elements.append(
        .box(
          ZoneBox(
            frame: rect, radius: .init(Size.editorTextButtonRadius),
            fill: Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorTextButtonFill))))
    }
    var left = rect.minX + padX
    if let glyph {
      let side = Size.editorTextButtonGlyph
      elements.append(
        .image(
          ZoneImage(
            frame: CGRect(x: left, y: rect.midY - side / 2, width: side, height: side),
            image: enabled ? (lit ? glyph.lit : glyph.normal) : glyph.disabled)))
      left += side + Size.editorTextButtonGap
    }
    let font = Fonts.editorTextButton
    let ink = lit ? Ink.textPrimary : Ink.textSecondary
    label(
      title, font, enabled ? ink : EditorStyle.scaledAlpha(ink, Theme.Opacity.disabled), x: left)
    left += DiffHeaderPicture.width(title, font)
    if let keyCap {
      left += Size.editorTextButtonKeyGap
      let capWidth = Self.keyCapWidth(keyCap)
      let capHeight = Size.editorKeyCap
      let cap = CGRect(x: left, y: rect.midY - capHeight / 2, width: capWidth, height: capHeight)
      elements.append(
        .box(
          ZoneBox(
            frame: cap, radius: .init(Size.editorKeyCapRadius),
            fill: Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorKeyCap))))
      let capFont = Fonts.editorKeyCap
      label(
        keyCap, capFont, Ink.textSecondary,
        x: cap.midX - DiffHeaderPicture.width(keyCap, capFont) / 2, top: cap.minY,
        height: capHeight)
    }
    if enabled { elements.append(.button(ZoneButton(id: control, frame: rect))) }
    x += width
  }

  static func buttonWidth(
    _ title: String, glyph: Bool, keyCap: String?, padX: CGFloat = Size.editorTextButtonPadX
  ) -> CGFloat {
    var width = padX * 2 + DiffHeaderPicture.width(title, Fonts.editorTextButton)
    if glyph { width += Size.editorTextButtonGlyph + Size.editorTextButtonGap }
    if let keyCap { width += Size.editorTextButtonKeyGap + keyCapWidth(keyCap) }
    return width
  }

  /// キーキャップの幅（文字と左右の余白 4。最小 18）。
  private static func keyCapWidth(_ key: String) -> CGFloat {
    max(
      Size.editorKeyCap,
      DiffHeaderPicture.width(key, Fonts.editorKeyCap) + Size.editorKeyCapPadX * 2)
  }
}
