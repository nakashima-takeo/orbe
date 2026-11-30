import AppKit

/// PR のパネルの変更ファイルの列の行の描き方（デザインの見本の `.tr`）。行の地の枠の中に、左から 6 の余白・字下げの線
/// （1 段 14）・シェブロンか空き（14）・チェック（14。左 4 右 6）・名前を並べ、右端から 8 の余白にバッジの字（幅 12）と、
/// その左 8 にコメントの数を置く。
extension PrRowView {
  /// 「概要」の行（地の左から 8・印 14・名前は印の右 6）。
  func draw(overview name: TextLine, _ colors: RowColors, in context: CGContext) {
    let ground = groundRect
    let size = Theme.Layout.editorPrRowGlyph
    let x = ground.minX + 8
    let color = isSelected ? colors.primary : colors.secondary
    RowGlyphShape.overview.draw(
      in: NSRect(x: x, y: snap(ground.midY - size / 2), width: size, height: size), color,
      in: context)
    let nameX = x + size + 6
    name.draw(
      at: nameX, top: snap((ground.height - name.height) / 2),
      width: max(0, ground.maxX - 8 - nameX), color, context)
  }

  /// フォルダの行: 字下げの線・シェブロン・チェック・連なりの名前（前の段は弱い色、最後の段は secondary）。
  func draw(_ folder: Folder, _ colors: RowColors, _ pr: PrRowColors, in context: CGContext) {
    var x = drawGuides(folder.depth, pr, in: context)
    let chevron = Theme.Layout.editorPrGuide
    drawChevron(at: x, size: chevron, open: folder.isOpen, colors.muted, in: context)
    x += chevron
    x = drawCheck(folder.check, pr, in: context)
    let right = groundRect.maxX - 8
    if let prefix = folder.prefix {
      let width = min(snap(prefix.width, .up), max(0, right - x))
      prefix.draw(at: x, top: top(folder.name), width: width, colors.muted, context)
      x += width
    }
    folder.name.draw(
      at: x, top: top(folder.name), width: max(0, right - x),
      isSelected ? colors.primary : colors.secondary, context)
  }

  /// ファイルの行: 字下げの線・空き・チェック・名前（確認済みは弱い色）・リストならディレクトリ（11 弱い色）・右端に
  /// コメントの数（印 12 と数 mono 10.5、間 3、stateWaiting）とバッジの字（mono 10.5 semibold）。
  func draw(
    _ file: File, _ colors: RowColors, _ scm: ScmRowColors, _ pr: PrRowColors,
    in context: CGContext
  ) {
    _ = drawGuides(file.depth, pr, in: context)
    var x = drawCheck(file.check, pr, in: context)
    let badgeWidth = Theme.Layout.editorPrBadge
    let badgeX = groundRect.maxX - 8 - badgeWidth
    file.badge.draw(
      at: snap(badgeX + (badgeWidth - file.badge.width) / 2), top: top(file.badge),
      scm.badge(file.badgeKind), context)
    var right = badgeX
    if let comments = file.comments {
      right -= 8 + snap(comments.width, .up)
      comments.draw(at: right, top: top(comments), pr.comments, context)
      let glyph = Theme.Layout.editorPrRowCommentGlyph
      right -= 3 + glyph
      RowGlyphShape.comment.draw(
        in: NSRect(x: right, y: snap(bounds.midY - glyph / 2), width: glyph, height: glyph),
        pr.comments, in: context)
    }
    let limit = right - 8
    let color =
      file.isViewed ? colors.muted : isSelected ? colors.primary : colors.secondary
    let nameWidth = min(snap(file.name.width, .up), max(0, limit - x))
    file.name.draw(at: x, top: top(file.name), width: nameWidth, color, context)
    x += nameWidth + 8
    file.directory?.draw(
      at: x, top: top(file.directory!), width: max(0, limit - x), colors.muted, context)
  }

  // MARK: - 小道具

  /// 確認済みのチェック 14（radius 4）を描き、その右の位置（右 6）を返す。付いていれば accent の地にレ点、一部なら accent の
  /// 地に横線、付いていなければ沈んだ地と淡い枠。
  private func drawCheck(_ check: Check, _ pr: PrRowColors, in context: CGContext) -> CGFloat {
    guard let rect = checkRect() else { return 0 }
    let radius = Theme.Layout.editorPrCheckboxRadius
    let on = check != .off
    fill(rect, radius: radius, on ? pr.checkOn : pr.checkGround, in: context)
    if !on {
      context.setStrokeColor(pr.checkBorder)
      context.setLineWidth(1)
      context.addPath(
        CGPath(
          roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius - 0.5,
          cornerHeight: radius - 0.5, transform: nil))
      context.strokePath()
    }
    switch check {
    case .on:
      let size: CGFloat = 10
      RowGlyphShape.check.draw(
        in: NSRect(x: rect.midX - size / 2, y: rect.midY - size / 2, width: size, height: size),
        pr.checkMark, in: context)
    case .partial:
      fill(
        NSRect(x: rect.midX - 3.5, y: rect.midY - 1, width: 7, height: 2), radius: 1, pr.checkMark,
        in: context)
    case .off: break
    }
    return rect.maxX + 6
  }

  /// 字下げの線（1 段 14・中央に 1 の線）を `depth` 段描き、その右の位置を返す。
  private func drawGuides(_ depth: Int, _ pr: PrRowColors, in context: CGContext) -> CGFloat {
    let guide = Theme.Layout.editorPrGuide
    var x = Self.leading
    context.setFillColor(pr.guide)
    for _ in 0..<depth {
      context.fill(NSRect(x: x + (guide - 1) / 2, y: 0, width: 1, height: bounds.height))
      x += guide
    }
    return x
  }
}
