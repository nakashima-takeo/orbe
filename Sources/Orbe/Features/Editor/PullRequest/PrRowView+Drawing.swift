import AppKit

extension PrRowView {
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

  func draw(_ folder: Folder, _ colors: RowColors, _ pr: PrRowColors, in context: CGContext) {
    drawGuides(folder.depth, pr, in: context)
    let chevron = Theme.Layout.editorTreeChevron
    drawChevron(
      at: Self.twistieX(folder.depth) + (Theme.Layout.editorTreeTwistie - chevron) / 2,
      size: chevron, open: folder.isOpen, colors.muted, in: context)
    var x = drawIcon(folder.icon, after: drawCheck(folder.check, pr, in: context))
    let right = groundRect.maxX - Theme.Layout.editorTreeRowTrailing
    if let prefix = folder.prefix,
      let fitted = prefix.fitted(right - x - snap(folder.name.width, .up))
    {
      prefix.draw(fitted, at: x, top: top(prefix), colors.secondary, context)
      x += snap(TextLine.width(of: fitted), .up)
    }
    folder.name.draw(
      at: x, top: top(folder.name), width: max(0, right - x), colors.primary, context)
  }

  func draw(
    _ file: File, _ colors: RowColors, _ scm: ScmRowColors, _ pr: PrRowColors,
    in context: CGContext
  ) {
    drawGuides(file.depth, pr, in: context)
    var x = drawIcon(file.icon, after: drawCheck(file.check, pr, in: context))
    let badgeWidth = Theme.Layout.editorTreeBadge
    let badgeX = groundRect.maxX - Theme.Layout.editorTreeRowTrailing - badgeWidth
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

  private func drawIcon(_ icon: NSImage?, after x: CGFloat) -> CGFloat {
    drawIcon(icon, at: x)
    return x + Theme.Layout.editorFileIcon + Theme.Layout.editorTreeIconGap
  }

  private func drawGuides(_ depth: Int, _ pr: PrRowColors, in context: CGContext) {
    context.setFillColor(pr.guide)
    for level in 0..<depth {
      context.fill(
        NSRect(
          x: snap(Self.twistieX(level) + Theme.Layout.editorTreeGuideOffset), y: 0, width: 1,
          height: bounds.height))
    }
  }
}
