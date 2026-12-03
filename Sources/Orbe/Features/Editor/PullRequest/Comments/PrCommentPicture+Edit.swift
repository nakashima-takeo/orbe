import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// 自分のコメントの編集と削除の絵の部品——「編集」「削除」の字のボタンと、編集の欄。
extension PrCommentPicture {
  /// コメントのメタの行の右の「編集」「削除」（`anchor` は、右端と縦の中央）。コメントが許すものだけを出し、編集している
  /// 間は「削除」だけを出す。GitHub から消えたコメントとスレッドには出さない。書き込めない間は押せない姿。出した
  /// ボタンの左端を返す（出さなければ `anchor` の x）。
  static func commentControls(
    _ entry: Entry, at anchor: CGPoint, _ canvas: inout PrCommentCanvas
  ) -> CGFloat {
    let state = canvas.state
    guard !entry.isGone, state.notice != .deleted else { return anchor.x }
    let comment = entry.comment
    let enabled = !state.isWriting && state.canSend
    var left = anchor.x
    if comment.canDelete {
      left -= textButton(
        .delete(comment: comment.id), .editorPrCommentDelete, enabled: enabled, at: anchor,
        &canvas)
    }
    if comment.canEdit, entry.editing == nil {
      if left < anchor.x { left -= Size.editorPrCommentButtonGap }
      left -= textButton(
        .edit(comment: comment.id), .editorPrCommentEdit, enabled: enabled,
        at: CGPoint(x: left, y: anchor.y), &canvas)
    }
    return left
  }

  /// 字のボタン 1 つ（エディター面の字のボタン `EditorTextButton` と同じ形——高さ 22・左右の余白 7・角丸 6・字 11.5。
  /// ホバーで `surfaceInk` の α .08 の地と primary の字）を、右端と縦の中央 `anchor` に置き、幅を返す。
  static func textButton(
    _ control: PrCommentControl, _ key: L10nKey, enabled: Bool, at anchor: CGPoint,
    _ canvas: inout PrCommentCanvas
  ) -> CGFloat {
    let font = Fonts.editorTextButton
    let label = L10n.string(key, canvas.state.language)
    let width = PrCommentStyle.width(label, font) + Size.editorTextButtonPadX * 2
    let height = Size.editorTextButton
    let rect = CGRect(
      x: anchor.x - width, y: anchor.y - height / 2, width: width, height: height)
    let hovered = enabled && canvas.state.hovered == control
    if hovered {
      canvas.elements.append(
        .box(
          ZoneBox(
            frame: rect, radius: .init(Size.editorTextButtonRadius),
            fill: Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorTextButtonFill))))
    }
    canvas.label(
      label, font: font,
      color: canvas.enabled(hovered ? Ink.textPrimary : Ink.textSecondary, enabled),
      x: rect.minX + Size.editorTextButtonPadX,
      baseline: PrCommentStyle.baseline(top: rect.minY, height: height, font: font))
    if enabled { canvas.button(control, rect) }
    return width
  }

  /// 編集の欄（コメントの本文の代わり。`area` の上端から、その幅で置く）: 上の空き 4、欄のブロック（入力欄と、右寄せの
  /// 「キャンセル」と主ボタンの「保存」。操作の段はいつも開く）、下の空き 8。「保存」は、欄の本文が送れて（空白と改行のほかの
  /// 字が在り、元の本文と違う）、コメントが GitHub に在り、書き込める間だけ押せる。コメントが GitHub から消えていれば、
  /// ボタンの下にその旨の文を出す。高さを返す。
  static func editor(
    _ entry: Entry, _ composer: PrCommentComposer, in area: CGRect,
    _ canvas: inout PrCommentCanvas
  ) -> CGFloat {
    let state = canvas.state
    let id = entry.comment.id
    let block = Block(
      placeholder: nil, hint: nil,
      buttons: [
        .init(.cancelEdit(comment: id), .commonCancel, .plain, !state.isWriting),
        .init(
          .save(comment: id), .editorPrCommentSave, .primary,
          !state.isWriting && state.canSend && composer.canSubmit && !entry.isGone),
      ], opens: true)
    let top = area.minY
    var y = top + Size.editorPrEditTop
    y += self.block(composer, block, at: CGPoint(x: area.minX, y: y), width: area.width, &canvas)
    if entry.isGone {
      let font = Fonts.editorPrThreadHead
      let height = font.pointSize * Fonts.editorPrThreadBodyLineHeight
      y += Size.editorPrThreadMetaGap
      canvas.label(
        truncated(
          L10n.string(.editorPrCommentDeleted, state.language), font: font, width: area.width),
        font: font, color: Ink.editorMuted, x: area.minX,
        baseline: PrCommentStyle.baseline(top: y, height: height, font: font))
      y += height
    }
    return y + Size.editorPrEditBottom - top
  }
}
