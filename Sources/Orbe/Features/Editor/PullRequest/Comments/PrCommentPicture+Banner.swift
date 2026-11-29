import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// 自分の未送信のコメント 1 つだけのスレッドの、畳んだ姿——書き終えた姿の 1 行の札と、書いている姿のカード。
extension PrCommentPicture.Shell {
  /// 1 行の札（外の空き 上 5・右 14・下 7・角丸 8・accent の薄い地。枠と影は無い）。
  static let banner = PrCommentPicture.Shell(
    top: Size.editorPrBannerTop, right: Size.editorPrBannerRight, bottom: Size.editorPrBannerBottom,
    radius: Size.editorPrBannerRadius, fill: Ink.editorPrBannerGround)

  /// カード（外の空き 上 6・右 14・下 9・角丸 10・スレッドの箱と同じ地・枠 1・影 0 10 26）。
  static let card = PrCommentPicture.Shell(
    top: Size.editorPrCardTop, right: Size.editorPrCardRight, bottom: Size.editorPrCardBottom,
    radius: Size.editorPrCardRadius, fill: Ink.editorPrThreadGround,
    stroke: .init(color: Ink.editorPrCardBorder, width: 1),
    shadow: .init(
      color: Ink.editorPrCardShadow, offset: Size.editorPrCardShadowY,
      blur: Size.editorPrCardShadowBlur))
}

extension PrCommentPicture {
  /// 1 行の札（高さ 32・左の余白 8 と右の余白 6・間 8・字 12）: 左から、アバター・書いた人・「未送信」の札・行の札・本文の
  /// 先頭 1 行（収まらなければ末尾を省く）、右に「編集」「削除」。札の全体が、スレッドを開く押せる場所で、「編集」「削除」は
  /// その上に積む（後に積んだ押せる場所が先に当たる）。
  static func banner(
    _ comment: GitHubPullRequestReview.Comment, _ state: State, width: CGFloat
  ) -> Composed {
    var canvas = PrCommentCanvas(state: state)
    let frame = box(width, .banner)
    let row = CGRect(
      x: frame.minX, y: frame.minY, width: frame.width, height: Size.editorPrBanner)
    canvas.button(.expand, row)
    let gap = Size.editorPrBannerGap
    let enabled = !state.isWriting && state.canSend
    var right = row.maxX - Size.editorPrBannerPadTrailing
    if comment.canDelete {
      right -= textButton(
        .delete(comment: comment.id), .editorPrCommentDelete, enabled: enabled,
        at: CGPoint(x: right, y: row.midY), &canvas)
      right -= gap
    }
    if comment.canEdit {
      right -= textButton(
        .edit(comment: comment.id), .editorPrCommentEdit, enabled: enabled,
        at: CGPoint(x: right, y: row.midY), &canvas)
      right -= gap
    }
    let left = identity(
      comment, authorFont: Fonts.editorPrBannerAuthor,
      from: row.minX + Size.editorPrBannerPadLeading, midY: row.midY, &canvas)
    let font = Fonts.editorPrBanner
    canvas.label(
      truncated(firstLine(comment.body), font: font, width: right - gap - left), font: font,
      color: Ink.textPrimary, x: left,
      baseline: PrCommentStyle.baseline(top: row.minY, height: row.height, font: font))
    return canvas.finish(frame, bottom: row.maxY, head: nil, shell: .banner)
  }

  /// カード: 頭（高さ 32 と下の線 1。左の余白 12 と右の余白 8。アバター・書いた人・「未送信」の札・行の札、右に「削除」）、
  /// 本文の欄（余白 10 12・高さ 46 以上。編集の欄 `composer` の入力欄）、右寄せの「保存」「取り消す」、置き場所の文、失敗の文。
  static func card(
    _ comment: GitHubPullRequestReview.Comment, _ composer: PrCommentComposer, _ state: State,
    width: CGFloat
  ) -> Composed {
    var canvas = PrCommentCanvas(state: state)
    let frame = box(width, .card)
    let head = CGRect(
      x: frame.minX, y: frame.minY, width: frame.width, height: Size.editorPrCardHead)
    _ = identity(
      comment, authorFont: Fonts.editorPrCardAuthor,
      from: head.minX + Size.editorPrCardHeadPadLeading, midY: head.midY, &canvas)
    if comment.canDelete, state.notice != .deleted {
      _ = textButton(
        .delete(comment: comment.id), .editorPrCommentDelete,
        enabled: !state.isWriting && state.canSend,
        at: CGPoint(x: head.maxX - Size.editorPrCardHeadPadTrailing, y: head.midY), &canvas)
    }
    canvas.elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: head.minX + 1, y: head.maxY - 1, width: head.width - 2, height: 1),
          fill: EditorStyle.hairline(0.08))))
    var y = head.maxY
    let field = composer.field
    let lines = CGFloat(field.lineCount) * field.style.lineHeight
    fieldContent(
      field,
      in: CGRect(
        x: frame.minX + Size.editorPrCardBodyPadX, y: y + Size.editorPrCardBodyPadY,
        width: max(0, frame.width - Size.editorPrCardBodyPadX * 2), height: lines), &canvas)
    y += max(Size.editorPrCardBody, lines + Size.editorPrCardBodyPadY * 2)
    y += editButtons(
      Entry(comment: comment, editing: composer, isGone: false), composer,
      right: frame.maxX - 1 - Size.editorPrThreadPadX, top: y, &canvas)
    y += Size.editorPrThreadListPadY
    y += notice(in: frame, top: y, &canvas)
    y += failure(in: frame, top: y, &canvas)
    return canvas.finish(frame, bottom: y, head: nil, shell: .card)
  }

  /// 書いた人の並び——アバター（18 の丸・頭文字）・書いた人（字体 `authorFont`）・「未送信」の札（字 10.5・待ちの色・枠 1・
  /// 角丸 4）・行の札（等幅 11・accent の明るい色・accent の薄い地・角丸 4）を、左端 `x` から間 8 で、縦の中央 `midY` に
  /// 並べる。次の部品の左端を返す。
  private static func identity(
    _ comment: GitHubPullRequestReview.Comment, authorFont: NSFont, from x: CGFloat,
    midY: CGFloat, _ canvas: inout PrCommentCanvas
  ) -> CGFloat {
    let gap = Size.editorPrBannerGap
    let baseline = { (height: CGFloat, font: NSFont) in
      PrCommentStyle.baseline(top: midY - height / 2, height: height, font: font)
    }
    var x = x
    let size = Size.editorPrBannerAvatar
    let avatar = CGRect(x: x, y: midY - size / 2, width: size, height: size)
    canvas.elements.append(
      .box(ZoneBox(frame: avatar, radius: .init(size / 2), fill: Ink.editorGhost)))
    let initials = initials(comment.author)
    let avatarFont = Fonts.editorPrBannerAvatar
    canvas.label(
      initials, font: avatarFont, color: Ink.textPrimary,
      x: avatar.midX - PrCommentStyle.width(initials, avatarFont) / 2,
      baseline: baseline(size, avatarFont))
    x = avatar.maxX + gap
    if let author = comment.author {
      canvas.label(
        author, font: authorFont, color: Ink.textPrimary, x: x,
        baseline: baseline(size, authorFont))
      x += PrCommentStyle.width(author, authorFont) + gap
    }
    let language = canvas.state.language
    x += tag(
      L10n.string(.editorPrThreadPending, language),
      TagLook(
        font: Fonts.editorTag, color: Ink.stateWaiting, height: Size.editorPrPendingTag,
        stroke: .init(color: Ink.editorPrPendingTagBorder, width: 1)),
      at: CGPoint(x: x, y: midY), &canvas)
    x += gap
    x += tag(
      lineLabel(canvas.state),
      TagLook(
        font: Fonts.editorPrLineRef, color: Ink.accentBright, height: Size.editorPrLineRef,
        fill: Ink.editorPrLineRefGround),
      at: CGPoint(x: x, y: midY), &canvas)
    return x + gap
  }

  /// 小さな札の見え方——字体・字の色・高さ・地・枠。
  private struct TagLook {
    let font: NSFont
    let color: NSColor
    let height: CGFloat
    var fill: NSColor?
    var stroke: ZoneBox.Stroke?
  }

  /// 小さな札 1 つ（エディター面の札 `EditorTag` と同じ左右の余白 6・角丸 4）を、見え方 `look` で、左端と縦の中央
  /// `origin` に置き、幅を返す。
  private static func tag(
    _ label: String, _ look: TagLook, at origin: CGPoint, _ canvas: inout PrCommentCanvas
  ) -> CGFloat {
    let width = PrCommentStyle.width(label, look.font) + Size.editorTagPadX * 2
    let rect = CGRect(
      x: origin.x, y: origin.y - look.height / 2, width: width, height: look.height)
    canvas.elements.append(
      .box(
        ZoneBox(
          frame: rect, radius: .init(Size.editorTagRadius), fill: look.fill, stroke: look.stroke)))
    canvas.label(
      label, font: look.font, color: look.color, x: rect.minX + Size.editorTagPadX,
      baseline: PrCommentStyle.baseline(top: rect.minY, height: look.height, font: look.font))
    return width
  }
}
