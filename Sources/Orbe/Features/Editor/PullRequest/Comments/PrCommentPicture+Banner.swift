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
  /// 1 行の札（高さ 32・左の余白 8 と右の余白 6・間 8・字 12）: 右に「編集」「削除」（GitHub から削除されたスレッドには
  /// 出さない）、左から、アバター・書いた人・「未送信」の札・行の札・本文の先頭 1 行。「編集」「削除」はいつも全部を出し、
  /// 左の並びは、「編集」「削除」の左端の手前までに収める（→ `identity`。本文の先頭 1 行は、並びの全部が入ったときだけ、
  /// 残った幅で末尾を省いて出す）。スレッドを開く押せる場所は、札の左端から「編集」「削除」の左端まで（「編集」「削除」と
  /// 重ねない）。
  static func banner(
    _ comment: GitHubPullRequestReview.Comment, _ state: State, width: CGFloat
  ) -> Composed {
    var canvas = PrCommentCanvas(state: state)
    let frame = box(width, .banner)
    let row = CGRect(
      x: frame.minX, y: frame.minY, width: frame.width, height: Size.editorPrBanner)
    let gap = Size.editorPrBannerGap
    let enabled = !state.isWriting && state.canSend
    var right = row.maxX - Size.editorPrBannerPadTrailing
    var buttonsLeft = row.maxX
    if comment.canDelete, state.notice != .deleted {
      right -= textButton(
        .delete(comment: comment.id), .editorPrCommentDelete, enabled: enabled,
        at: CGPoint(x: right, y: row.midY), &canvas)
      buttonsLeft = right
      right -= gap
    }
    if comment.canEdit, state.notice != .deleted {
      right -= textButton(
        .edit(comment: comment.id), .editorPrCommentEdit, enabled: enabled,
        at: CGPoint(x: right, y: row.midY), &canvas)
      buttonsLeft = right
      right -= gap
    }
    canvas.button(
      .expand,
      CGRect(x: row.minX, y: row.minY, width: buttonsLeft - row.minX, height: row.height))
    let (left, isWhole) = identity(
      comment, authorFont: Fonts.editorPrBannerAuthor,
      in: (row.minX + Size.editorPrBannerPadLeading)..<right, midY: row.midY, &canvas)
    let font = Fonts.editorPrBanner
    let room = (buttonsLeft < row.maxX ? right - gap : right) - left
    if isWhole, let text = fitted(firstLine(comment.body), font: font, width: room) {
      canvas.label(
        text, font: font, color: Ink.textPrimary, x: left,
        baseline: PrCommentStyle.baseline(top: row.minY, height: row.height, font: font))
    }
    return canvas.finish(frame, bottom: row.maxY, head: nil, shell: .banner)
  }

  /// カード: 頭（高さ 32 と下の線 1。左の余白 12 と右の余白 8。アバター・書いた人・「未送信」の札・行の札、右に「削除」。
  /// 左の並びは、「削除」の左端の手前までに収める → `identity`）、
  /// 本文の欄（余白 10 12・高さ 46 以上。欄の部品 `composer` の入力欄を置く）、右寄せの「保存」「取り消す」、置き場所の文、
  /// 失敗の文。
  static func card(
    _ comment: GitHubPullRequestReview.Comment, _ composer: PrCommentComposer, _ state: State,
    width: CGFloat
  ) -> Composed {
    var canvas = PrCommentCanvas(state: state)
    let frame = box(width, .card)
    let head = CGRect(
      x: frame.minX, y: frame.minY, width: frame.width, height: Size.editorPrCardHead)
    var right = head.maxX - Size.editorPrCardHeadPadTrailing
    if comment.canDelete, state.notice != .deleted {
      right -= textButton(
        .delete(comment: comment.id), .editorPrCommentDelete,
        enabled: !state.isWriting && state.canSend, at: CGPoint(x: right, y: head.midY),
        &canvas)
      right -= Size.editorPrBannerGap
    }
    _ = identity(
      comment, authorFont: Fonts.editorPrCardAuthor,
      in: (head.minX + Size.editorPrCardHeadPadLeading)..<right, midY: head.midY, &canvas)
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
  /// 角丸 4）・行の札（等幅 11・accent の明るい色・accent の薄い地・角丸 4）を、x の範囲 `span` の左端から間 8 で、縦の中央
  /// `midY` に並べる。範囲に収まらなければ、書いた人（末尾を省き、1 字も入らなければ出さない）・行の札・「未送信」の札の順に
  /// 譲る（先に譲るものが残っている間は、後のものを譲らない——行の札を出せない幅では、書いた人も出さない）。次の部品の
  /// 左端と、並びの全部が省かずに入ったかを返す。
  private static func identity(
    _ comment: GitHubPullRequestReview.Comment, authorFont: NSFont, in span: Range<CGFloat>,
    midY: CGFloat, _ canvas: inout PrCommentCanvas
  ) -> (next: CGFloat, isWhole: Bool) {
    let gap = Size.editorPrBannerGap
    let baseline = { (height: CGFloat, font: NSFont) in
      PrCommentStyle.baseline(top: midY - height / 2, height: height, font: font)
    }
    let size = Size.editorPrBannerAvatar
    let pending = TagLook(
      label: L10n.string(.editorPrThreadPending, canvas.state.language), font: Fonts.editorTag,
      color: Ink.stateWaiting, height: Size.editorPrPendingTag,
      stroke: .init(color: Ink.editorPrPendingTagBorder, width: 1))
    let line = TagLook(
      label: lineLabel(canvas.state), font: Fonts.editorPrLineRef, color: Ink.accentBright,
      height: Size.editorPrLineRef, fill: Ink.editorPrLineRefGround)
    var room = span.upperBound - span.lowerBound - size
    let showsPending = room >= gap + pending.width
    if showsPending { room -= gap + pending.width }
    let showsLine = showsPending && room >= gap + line.width
    if showsLine { room -= gap + line.width }
    let author =
      showsLine ? comment.author.flatMap { fitted($0, font: authorFont, width: room - gap) } : nil

    var x = span.lowerBound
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
    if let author {
      canvas.label(
        author, font: authorFont, color: Ink.textPrimary, x: x,
        baseline: baseline(size, authorFont))
      x += PrCommentStyle.width(author, authorFont) + gap
    }
    if showsPending { x += tag(pending, at: CGPoint(x: x, y: midY), &canvas) + gap }
    if showsLine { x += tag(line, at: CGPoint(x: x, y: midY), &canvas) + gap }
    return (x, showsLine && author == comment.author)
  }

  /// 小さな札の見え方——文言・字体・字の色・高さ・地・枠。
  private struct TagLook {
    let label: String
    let font: NSFont
    let color: NSColor
    let height: CGFloat
    var fill: NSColor?
    var stroke: ZoneBox.Stroke?

    /// 札の幅（エディター面の札 `EditorTag` と同じ左右の余白 6）。
    @MainActor var width: CGFloat { PrCommentStyle.width(label, font) + Size.editorTagPadX * 2 }
  }

  /// 小さな札 1 つ（エディター面の札 `EditorTag` と同じ左右の余白 6・角丸 4）を、見え方 `look` で、左端と縦の中央
  /// `origin` に置き、幅を返す。
  private static func tag(
    _ look: TagLook, at origin: CGPoint, _ canvas: inout PrCommentCanvas
  ) -> CGFloat {
    let width = look.width
    let rect = CGRect(
      x: origin.x, y: origin.y - look.height / 2, width: width, height: look.height)
    canvas.elements.append(
      .box(
        ZoneBox(
          frame: rect, radius: .init(Size.editorTagRadius), fill: look.fill, stroke: look.stroke)))
    canvas.label(
      look.label, font: look.font, color: look.color, x: rect.minX + Size.editorTagPadX,
      baseline: PrCommentStyle.baseline(top: rect.minY, height: look.height, font: look.font))
    return width
  }
}
