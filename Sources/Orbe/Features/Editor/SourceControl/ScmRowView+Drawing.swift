import AppKit

/// 変更の列の行の描き方。
extension ScmRowView {
  /// 「すべての変更」の行（帯 20、padding 0 8）: 一覧アイコン 14・間 6・名前 12（選んでいれば primary、ほかは secondary）・
  /// 右端に件数のバッジ（最小幅 17・高さ 15・丸）。
  func draw(_ all: AllChanges, _ colors: RowColors, _ scm: ScmRowColors, in context: CGContext) {
    let band = self.band
    let pad = Theme.Layout.editorScmFilePadX
    let gap = Theme.Layout.editorScmFileGap
    let glyph = Theme.Layout.editorScmAllGlyph
    let color = isSelected ? colors.primary : colors.secondary
    let iconX = band.minX + pad
    RowGlyphShape.viewAsList.draw(
      in: NSRect(x: iconX, y: snap(band.midY - glyph / 2), width: glyph, height: glyph), color,
      in: context)
    let countWidth = max(
      Theme.Layout.editorScmCountMin,
      snap(all.count.width, .up) + Theme.Layout.editorScmCountPadX * 2)
    let height = Theme.Layout.editorScmCountHeight
    let badge = NSRect(
      x: band.maxX - pad - countWidth, y: snap(band.midY - height / 2), width: countWidth,
      height: height)
    fill(badge, radius: height / 2, scm.count, in: context)
    all.count.draw(
      at: snap(badge.midX - all.count.width / 2), top: centered(all.count, in: badge),
      colors.secondary, context)
    let nameX = iconX + glyph + gap
    all.label.draw(
      at: nameX, top: centered(all.label, in: band), width: max(0, badge.minX - gap - nameX),
      color, context)
  }

  /// 区分の見出し（帯 22、padding 0 4 0 8）: 名前 11 semibold（ステージ済みは primary、変更は secondary。乗れば primary）・
  /// 間 6・件数のバッジ（最小幅 17・高さ 15・丸。ステージ済みはアクセントの地と字）・右端に一括操作。
  func draw(_ header: Header, _ colors: RowColors, _ scm: ScmRowColors, in context: CGContext) {
    let band = self.band
    let x = band.minX + Theme.Layout.editorScmSectionLeading
    let staged = header.section == .staged
    let lit = staged || isHovered || isSelected
    let rects = buttonRects()
    let countWidth = max(
      Theme.Layout.editorScmCountMin,
      snap(header.count.width, .up) + Theme.Layout.editorScmCountPadX * 2)
    let right = (rects.first?.1.minX ?? band.maxX) - Theme.Layout.editorScmSectionNameGap
    let labelWidth = min(
      snap(header.label.width, .up),
      max(0, right - x - Theme.Layout.editorScmSectionNameGap - countWidth))
    header.label.draw(
      at: x, top: centered(header.label, in: band), width: labelWidth,
      lit ? colors.primary : colors.secondary, context)
    let height = Theme.Layout.editorScmCountHeight
    let badge = NSRect(
      x: x + labelWidth + Theme.Layout.editorScmSectionNameGap,
      y: snap(band.midY - height / 2), width: countWidth, height: height)
    fill(badge, radius: height / 2, staged ? scm.stagedCount : scm.count, in: context)
    header.count.draw(
      at: snap(badge.midX - header.count.width / 2), top: centered(header.count, in: badge),
      staged ? scm.accent : colors.secondary, context)
    drawButtons(
      rects, glyph: Theme.Layout.editorScmBulkGlyph, hover: scm.bulkHover, colors, in: context)
  }

  /// ファイルの行 20（padding 0 8）: アイコン 13・間 6・名前 12（省かない）・間 6・ディレクトリ mono 11（控えめな字。残りに
  /// 詰めて末尾を省く）・操作のボタン 20（間 2）・間 4・状態の字（幅 12・中央）。名前は普通の字の色（選んでいれば primary）。
  func draw(_ file: File, _ colors: RowColors, _ scm: ScmRowColors, in context: CGContext) {
    let band = self.band
    let gap = Theme.Layout.editorScmFileGap
    var x = band.minX + Theme.Layout.editorScmFilePadX
    drawIcon(file.icon, at: x)
    x += Theme.Layout.editorFileIcon + gap
    let column = band.maxX - Theme.Layout.editorScmFilePadX - Theme.Layout.editorScmBadge
    file.badge.draw(
      at: snap(column + (Theme.Layout.editorScmBadge - file.badge.width) / 2),
      top: top(file.badge), scm.badge(file.badgeKind), context)
    let rects = buttonRects()
    drawButtons(
      rects.filter { isHovered || isSelected || !$0.0.hoverOnly },
      glyph: Theme.Layout.editorScmRowGlyph, hover: scm.buttonHover, colors, in: context)
    let limit = (rects.first?.1.minX ?? column) - gap
    let nameWidth = min(snap(file.name.width, .up), max(0, limit - x))
    file.name.draw(
      at: x, top: top(file.name), width: nameWidth, isSelected ? colors.primary : colors.secondary,
      context)
    x += nameWidth + gap
    file.directory.draw(
      at: x, top: top(file.directory), width: max(0, limit - x), colors.tertiary, context)
  }

  /// 行の中のボタン（角丸 4。乗れば地と字が primary に上がる。既定の字 muted）。押せない姿は地を付けず、字を muted .35 にする。
  private func drawButtons(
    _ rects: [(Button, NSRect)], glyph size: CGFloat, hover: CGColor, _ colors: RowColors,
    in context: CGContext
  ) {
    let scm = ScmRowColors.of(effectiveAppearance)
    for (button, rect) in rects {
      let hovered = button.isEnabled && pointer.map(rect.contains) == true
      if hovered { fill(rect, radius: Theme.Radius.sm, hover, in: context) }
      let color =
        !button.isEnabled ? scm.buttonDisabled : hovered ? colors.primary : colors.muted
      button.glyph.draw(
        in: NSRect(x: rect.midX - size / 2, y: rect.midY - size / 2, width: size, height: size),
        color, in: context)
    }
  }

  /// 文字 `text` を枠 `rect` の縦の中央に置いたときの上端。
  private func centered(_ text: TextLine, in rect: NSRect) -> CGFloat {
    snap(rect.minY + (rect.height - text.height) / 2)
  }
}
