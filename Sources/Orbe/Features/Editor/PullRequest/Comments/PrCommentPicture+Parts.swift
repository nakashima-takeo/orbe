import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

extension PrCommentPicture {
  @discardableResult
  static func header(
    _ thread: GitHubPullRequestReview.Thread, collapsed: Bool, in frame: CGRect, top: CGFloat,
    _ canvas: inout PrCommentCanvas
  ) -> CGFloat {
    let font = Fonts.editorPrThreadHead
    let height = Size.editorPrThreadHead
    let baseline = PrCommentStyle.baseline(top: top, height: height, font: font)
    let state = canvas.state
    canvas.label(
      lineLabel(state), font: font, color: Ink.editorMuted,
      x: frame.minX + 1 + Size.editorPrThreadPadX, baseline: baseline)
    var right = frame.maxX - 1 - Size.editorPrThreadPadX
    var foldRight = frame.maxX
    let resolve: L10nKey? =
      thread.isResolved
      ? (thread.canUnresolve ? .editorPrThreadUnresolve : nil)
      : (thread.canResolve ? .editorPrThreadResolve : nil)
    if let resolve {
      right -= textButton(
        .resolve, resolve, enabled: !state.isWriting && state.canSend,
        at: CGPoint(x: right, y: top + height / 2), &canvas)
      foldRight = right
      right -= Size.editorPrThreadGap
    }
    if collapsed || state.canCollapse {
      canvas.button(
        collapsed ? .expand : .collapse,
        CGRect(x: frame.minX, y: top, width: foldRight - frame.minX, height: height))
    }
    if thread.comments.contains(where: \.isPending) {
      let pending = Fonts.editorPrThreadPending
      let label = L10n.string(.editorPrThreadPending, state.language)
      right -= PrCommentStyle.width(label, pending)
      canvas.label(
        label, font: pending, color: Ink.editorWaiting, x: right,
        baseline: PrCommentStyle.baseline(top: top, height: height, font: pending))
      let dot = Size.editorPrThreadDot
      right -= Theme.Space.tick + dot
      canvas.elements.append(
        .box(
          ZoneBox(
            frame: CGRect(x: right, y: top + (height - dot) / 2, width: dot, height: dot),
            radius: .init(dot / 2), fill: Ink.editorWaiting)))
    } else if thread.isResolved {
      let label = L10n.string(.editorPrThreadResolved, state.language)
      right -= PrCommentStyle.width(label, font)
      canvas.label(label, font: font, color: Ink.editorMuted, x: right, baseline: baseline)
    }
    return right
  }

  static func comment(
    _ entry: Entry, in frame: CGRect, top: CGFloat, _ canvas: inout PrCommentCanvas
  ) -> CGFloat {
    let comment = entry.comment
    let size = Size.editorPrThreadAvatar
    let avatar = CGRect(
      x: frame.minX + 1 + Size.editorPrThreadPadX, y: top, width: size, height: size)
    canvas.elements.append(
      .box(ZoneBox(frame: avatar, radius: .init(size / 2), fill: Ink.editorGhost)))
    let initials = initials(comment.author)
    let avatarFont = Fonts.editorPrThreadAvatar
    canvas.label(
      initials, font: avatarFont, color: Ink.textPrimary,
      x: avatar.midX - PrCommentStyle.width(initials, avatarFont) / 2,
      baseline: PrCommentStyle.baseline(top: avatar.minY, height: size, font: avatarFont))
    let left = avatar.maxX + Size.editorPrThreadAvatarGap
    let right = frame.maxX - 1 - Size.editorPrThreadPadX
    let metaHeight = Fonts.editorPrThreadHead.pointSize * Fonts.editorPrThreadBodyLineHeight
    let controls = commentControls(
      entry, at: CGPoint(x: right, y: top + metaHeight / 2), &canvas)
    let limit = controls < right ? controls - Size.editorPrThreadMetaGap : right
    meta(
      comment, in: CGRect(x: left, y: top, width: max(0, limit - left), height: metaHeight),
      &canvas)
    var y = top + metaHeight
    if let composer = entry.editing {
      y += editor(
        entry, composer, in: CGRect(x: left, y: y, width: max(0, right - left), height: 0),
        &canvas)
    } else if let body = entry.body {
      y += Size.editorPrThreadBodyTop
      canvas.place(body, comment: comment.id, at: CGPoint(x: left, y: y))
      y += body.height
    }
    return max(size, y - top)
  }

  private static func meta(
    _ comment: GitHubPullRequestReview.Comment, in area: CGRect, _ canvas: inout PrCommentCanvas
  ) {
    let small = Fonts.editorPrThreadHead
    let baseline = PrCommentStyle.baseline(top: area.minY, height: area.height, font: small)
    let gap = Size.editorPrThreadMetaGap
    let language = canvas.state.language
    let when = PrCommentStyle.ago(comment.createdAt, language)
    let badge = Fonts.editorTag
    let pending = comment.isPending ? L10n.string(.editorPrThreadPending, language) : nil
    let width = pending.map { PrCommentStyle.width($0, badge) + Size.editorTagPadX * 2 } ?? 0
    var room = area.width
    let showsBadge = pending != nil && room >= width
    if showsBadge { room -= width + gap }
    let whenWidth = PrCommentStyle.width(when, small)
    let showsWhen = room >= whenWidth
    if showsWhen { room -= whenWidth + gap }
    var x = area.minX
    if showsWhen,
      let author = comment.author.flatMap({
        fitted($0, font: Fonts.editorPrThreadAuthor, width: room)
      })
    {
      canvas.label(
        author, font: Fonts.editorPrThreadAuthor, color: Ink.textPrimary, x: x,
        baseline: baseline)
      x += PrCommentStyle.width(author, Fonts.editorPrThreadAuthor) + gap
    }
    if showsWhen {
      canvas.label(when, font: small, color: Ink.editorTertiary, x: x, baseline: baseline)
      x += whenWidth + gap
    }
    guard showsBadge, let pending else { return }
    let height = (badge.ascender - badge.descender).rounded(.up) + Size.editorTagPadY * 2
    let frame = CGRect(
      x: x, y: area.minY + (area.height - height) / 2, width: width, height: height)
    canvas.elements.append(
      .box(
        ZoneBox(
          frame: frame, radius: .init(Size.editorTagRadius),
          stroke: .init(color: Ink.editorPrPendingBorder, width: 1))))
    canvas.label(
      pending, font: badge, color: Ink.editorWaiting, x: x + Size.editorTagPadX,
      baseline: PrCommentStyle.baseline(top: frame.minY, height: height, font: badge))
  }

  static func notice(in frame: CGRect, top: CGFloat, _ canvas: inout PrCommentCanvas) -> CGFloat {
    guard let notice = canvas.state.notice else { return 0 }
    return note(
      L10n.string(notice.key, canvas.state.language), color: Ink.editorMuted, in: frame, top: top,
      &canvas)
  }

  static func band(in frame: CGRect, top: CGFloat, _ canvas: inout PrCommentCanvas) -> CGFloat {
    guard let band = canvas.state.band else { return 0 }
    let text = band.text(canvas.state.language)
    let font = Fonts.editorPrThreadBand
    let lineHeight = font.pointSize * Fonts.editorPrThreadBandLineHeight
    let left = frame.minX + 1 + Size.editorPrBandPadX
    let lines = PrCommentStyle.wrapped(
      text, font, width: max(1, frame.maxX - 1 - Size.editorPrBandPadX - left))
    let height = Size.editorPrBandPadY * 2 + CGFloat(lines.count) * lineHeight
    let area = CGRect(x: frame.minX + 1, y: top, width: frame.width - 2, height: height)
    canvas.elements.append(
      .box(
        ZoneBox(
          frame: area, radius: .init(top: 0, bottom: Size.editorPrThreadRadius - 1),
          fill: band.ground)))
    canvas.elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: area.minX, y: top, width: area.width, height: 1), fill: band.line)))
    for (row, string) in lines.enumerated() {
      canvas.label(
        string, font: font, color: band.ink, x: left,
        baseline: PrCommentStyle.baseline(
          top: top + Size.editorPrBandPadY + CGFloat(row) * lineHeight, height: lineHeight,
          font: font))
    }
    return height
  }

  static func note(
    _ text: String, color: NSColor, in frame: CGRect, top: CGFloat, _ canvas: inout PrCommentCanvas
  ) -> CGFloat {
    let font = Fonts.editorPrThreadHead
    let height = font.pointSize * Fonts.editorPrThreadBodyLineHeight
    let left = frame.minX + 1 + Size.editorPrThreadPadX
    canvas.label(
      truncated(text, font: font, width: frame.maxX - 1 - Size.editorPrThreadPadX - left),
      font: font, color: color, x: left,
      baseline: PrCommentStyle.baseline(top: top, height: height, font: font))
    return height + Size.editorPrComposerBottom
  }
}

extension PrCommentBand {
  fileprivate func text(_ language: Language) -> String {
    switch self {
    case .failure(let text): text
    case .conflict: L10n.string(.editorPrThreadConflict, language)
    }
  }

  fileprivate var ink: NSColor {
    switch self {
    case .failure: Theme.Color.danger
    case .conflict: Theme.Color.editorWaiting
    }
  }

  fileprivate var ground: NSColor {
    switch self {
    case .failure: Theme.Color.editorPrFailureBand
    case .conflict: Theme.Color.editorPrConflictBand
    }
  }

  fileprivate var line: NSColor {
    switch self {
    case .failure: Theme.Color.editorPrFailureBandLine
    case .conflict: Theme.Color.editorPrConflictBandLine
    }
  }
}
