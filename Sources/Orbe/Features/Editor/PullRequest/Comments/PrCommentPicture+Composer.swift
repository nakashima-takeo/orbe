import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// 欄のブロックの操作の段の左に出す案内——すぐ公開する返信の案内と、未送信のレビューへ積む案内（積まれたコメントの件数。不明なら
/// nil。0 か nil なら件数を出さない）。
enum PrComposerHint {
  case publish
  case pendingReview(comments: Int?)
}

/// 欄のブロックのボタン 1 つ——押せる場所・文言・形（主＝地が accent で ⌘↵ の札つき／副＝薄い地／字だけ）・押せるか。
struct PrComposerButton {
  enum Kind: Hashable {
    case primary
    case secondary
    case plain
  }

  let control: PrCommentControl
  let key: L10nKey
  let kind: Kind
  let enabled: Bool

  init(_ control: PrCommentControl, _ key: L10nKey, _ kind: Kind, _ enabled: Bool) {
    self.control = control
    self.key = key
    self.kind = kind
    self.enabled = enabled
  }
}

/// 案内の字と字体と色。
private struct HintStyle {
  let text: String
  let font: NSFont
  let color: NSColor
}

/// ボタンの中身——文言と、スピナーを置くか・⌘↵ の札を置くか。
private struct ButtonContent {
  let label: String
  let spinner: Bool
  let keyCap: Bool
}

/// 欄のブロック——返信欄・新しいコメントの欄・編集の欄が同じ部品で描く。上に全幅の入力欄（入力の段）、開いていれば下に
/// 左の案内と右寄せのボタンの並び（操作の段）。
extension PrCommentPicture {
  /// 欄のブロックの中身——空の入力欄のプレースホルダ（無ければ nil）・操作の段の左の案内・ボタン（左から順。主ボタンは
  /// 右端）・操作の段を開くか。
  struct Block {
    let placeholder: L10nKey?
    let hint: PrComposerHint?
    let buttons: [PrComposerButton]
    let opens: Bool
  }

  /// 欄のブロックを左上 `origin`・幅 `width` に置き、高さを返す。入力の段は入力欄の箱（上下の余白 5・左右の余白 9・
  /// 1 行の高さは入力欄の字の行の高さ。改行ごとに 1 行伸びる）。操作の段は入力の段の 8 下に置き、案内とボタンの並びが 1 行に
  /// 収まらなければ案内を上の行（収まらなければ末尾を省く）、ボタンの並びを下の行にする。ボタンの並びが 1 行に収まらなければ、
  /// 右寄せのまま後ろから詰めて行を分ける（主ボタンは最後の行の右端）。
  static func block(
    _ composer: PrCommentComposer, _ block: Block, at origin: CGPoint, width: CGFloat,
    _ canvas: inout PrCommentCanvas
  ) -> CGFloat {
    let left = origin.x
    let top = origin.y
    let field = composer.field
    let input = CGRect(
      x: left, y: top, width: width,
      height: CGFloat(field.lineCount) * field.style.lineHeight + Size.editorPrFieldPadY * 2)
    fieldBox(composer, in: input, placeholder: block.placeholder, &canvas)
    guard block.opens else { return input.height }
    var y = input.maxY + Size.editorPrComposerGap
    let right = left + width
    let gap = Size.editorPrButtonGap
    let widths = block.buttons.map { buttonWidth($0, canvas.state) }
    let total = widths.reduce(0, +) + gap * CGFloat(max(0, widths.count - 1))
    if let hint = block.hint {
      let natural = hintWidth(hint, canvas.state.language)
      if natural + Size.editorPrThreadGap + total <= width {
        self.hint(hint, left: left, width: natural, top: y, &canvas)
      } else {
        self.hint(hint, left: left, width: width, top: y, &canvas)
        y += Size.editorPrButton + gap
      }
    }
    let rows = buttonRows(widths, width: width)
    for (index, row) in rows.enumerated() {
      if index > 0 { y += Size.editorPrButton + gap }
      var x = right
      for button in row.reversed() {
        x -= widths[button]
        self.button(block.buttons[button], left: x, top: y, &canvas)
        x -= gap
      }
    }
    return y + Size.editorPrButton - top
  }

  /// ボタンの幅 `widths` を、幅 `width` の行へ後ろから詰めて分けた、行ごとのボタンの添字（上の行から）。
  private static func buttonRows(_ widths: [CGFloat], width: CGFloat) -> [[Int]] {
    var rows: [[Int]] = []
    var row: [Int] = []
    var used: CGFloat = 0
    for index in widths.indices.reversed() {
      let added = (row.isEmpty ? 0 : Size.editorPrButtonGap) + widths[index]
      if !row.isEmpty, used + added > width {
        rows.insert(row, at: 0)
        row = []
        used = 0
      }
      used += row.isEmpty ? widths[index] : added
      row.insert(index, at: 0)
    }
    if !row.isEmpty { rows.insert(row, at: 0) }
    return rows
  }

  /// 入力欄の箱（角丸 7・地 `surfaceInk` の α .065・罫線の色の枠 1。入力欄が主〔キーの効く先〕の間は地 α .08・accent の α .6 の枠 1.5）を
  /// `input` に敷き、上下 5・左右 9 の余白の内に入力欄の中身を置く。空の入力欄には、`placeholder` の文言を出す。
  static func fieldBox(
    _ composer: PrCommentComposer, in input: CGRect, placeholder: L10nKey?,
    _ canvas: inout PrCommentCanvas
  ) {
    let field = composer.field
    let writing = canvas.state.isWriting
    let focused = composer.isPrimary && !writing
    canvas.elements.append(
      .box(
        ZoneBox(
          frame: input, radius: .init(Size.editorFieldRadius),
          fill: Ink.surfaceInk.withAlphaComponent(
            focused ? Theme.Opacity.editorPrFieldFocused : Theme.Opacity.editorPrField),
          stroke: .init(
            color: canvas.enabled(
              focused ? Ink.editorPrFieldFocus : EditorStyle.hairline(0.08), !writing),
            width: focused ? Size.editorFieldFocusStroke : 1))))
    let lineHeight = field.style.lineHeight
    let text = CGRect(
      x: input.minX + Size.editorPrFieldPadX, y: input.minY + Size.editorPrFieldPadY,
      width: max(0, input.width - Size.editorPrFieldPadX * 2),
      height: CGFloat(field.lineCount) * lineHeight)
    if let placeholder, field.string.isEmpty {
      let font = field.style.font
      canvas.label(
        truncated(
          L10n.string(placeholder, canvas.state.language), font: font, width: text.width),
        font: font, color: Ink.editorMuted, x: text.minX,
        baseline: PrCommentStyle.baseline(top: text.minY, height: lineHeight, font: font))
    }
    fieldContent(field, in: text, &canvas)
  }

  /// 入力欄 `field` の中身を矩形 `text` に置く。書き込みの最中は入力欄を置かず（打てない）、入力欄の本文を押せない姿の字で描く。
  static func fieldContent(
    _ field: ZoneTextField, in text: CGRect, _ canvas: inout PrCommentCanvas
  ) {
    guard canvas.state.isWriting else {
      canvas.elements.append(.field(ZoneField(frame: text, field: field)))
      return
    }
    let font = field.style.font
    let lineHeight = field.style.lineHeight
    for (row, string) in field.string.components(separatedBy: "\n").enumerated() {
      canvas.label(
        string, font: font, color: canvas.enabled(field.style.textColor, false), x: text.minX,
        baseline: PrCommentStyle.baseline(
          top: text.minY + CGFloat(row) * lineHeight, height: lineHeight, font: font))
    }
  }

  // MARK: - 案内

  private static func hintStyle(_ hint: PrComposerHint, _ language: Language) -> HintStyle {
    switch hint {
    case .publish:
      HintStyle(
        text: L10n.string(.editorPrThreadPublishHint, language), font: Fonts.editorPrThreadHint,
        color: Ink.editorMuted)
    case .pendingReview(let comments):
      HintStyle(
        text: comments.flatMap { $0 > 0 ? $0 : nil }.map {
          L10n.format(.editorPrThreadPendingHintCount, language, $0)
        } ?? L10n.string(.editorPrThreadPendingHint, language),
        font: Fonts.editorPrThreadPending, color: Ink.editorWaiting)
    }
  }

  /// 案内の点の幅（点 6 と字との間 5。未送信のレビューへの案内だけ）。
  private static func hintDot(_ hint: PrComposerHint) -> CGFloat {
    guard case .pendingReview = hint else { return 0 }
    return Size.editorPrThreadDot + Size.editorPrHintDotGap
  }

  /// 案内を省かずに出す幅。
  private static func hintWidth(_ hint: PrComposerHint, _ language: Language) -> CGFloat {
    let style = hintStyle(hint, language)
    return hintDot(hint) + PrCommentStyle.width(style.text, style.font)
  }

  /// 案内を左端 `left`・幅 `width`（収まらなければ字の末尾を省く）・高さはボタンと同じ行の上端 `top` に置く。未送信の
  /// レビューへの案内は、待ちの色の点 6 と字（sans 11 medium）、すぐ公開する返信の案内は、控えめな字（sans 11）。
  private static func hint(
    _ hint: PrComposerHint, left: CGFloat, width: CGFloat, top: CGFloat,
    _ canvas: inout PrCommentCanvas
  ) {
    let style = hintStyle(hint, canvas.state.language)
    let (text, font, color) = (style.text, style.font, style.color)
    let height = Size.editorPrButton
    let dot = hintDot(hint)
    if dot > 0 {
      let size = Size.editorPrThreadDot
      canvas.elements.append(
        .box(
          ZoneBox(
            frame: CGRect(x: left, y: top + (height - size) / 2, width: size, height: size),
            radius: .init(size / 2), fill: color)))
    }
    canvas.label(
      truncated(text, font: font, width: width - dot), font: font, color: color, x: left + dot,
      baseline: PrCommentStyle.baseline(top: top, height: height, font: font))
  }

  // MARK: - ボタン

  /// 送信中の字（返信のボタンだけ。すぐ公開する返信は「送信中…」、レビューに積む返信は「追加中…」）。
  private static func sendingKey(_ control: PrCommentControl) -> L10nKey? {
    guard case .reply(let delivery, _) = control else { return nil }
    return delivery == .published ? .editorPrThreadSending : .editorPrThreadAdding
  }

  /// ボタン `button` の中身——送信中のボタンなら、スピナーと送信中の字。そうでなければ文言と、主ボタンなら ⌘↵ の札。
  private static func content(_ button: PrComposerButton, _ state: State) -> ButtonContent {
    if state.sendingReply == button.control, let key = sendingKey(button.control) {
      return ButtonContent(label: L10n.string(key, state.language), spinner: true, keyCap: false)
    }
    return ButtonContent(
      label: L10n.string(button.key, state.language), spinner: false,
      keyCap: button.kind == .primary)
  }

  private static func font(_ kind: PrComposerButton.Kind) -> NSFont {
    kind == .primary ? Fonts.editorPrThreadPrimaryButton : Fonts.editorPrThreadButton
  }

  /// ⌘↵ の札の字。
  private static let keyCapLabel = "⌘↵"

  private static func keyCapWidth() -> CGFloat {
    max(
      Size.editorPrKeyCap,
      PrCommentStyle.width(keyCapLabel, Fonts.editorPrThreadKeyCap) + Size.editorPrKeyCapPadX * 2)
  }

  private static func buttonWidth(_ button: PrComposerButton, _ state: State) -> CGFloat {
    let content = content(button, state)
    let (label, spinner, keyCap) = (content.label, content.spinner, content.keyCap)
    var width = PrCommentStyle.width(label, font(button.kind)) + Size.editorPrButtonPadX * 2
    if spinner { width += Size.editorPrSpinner + Size.editorPrSpinnerGap }
    if keyCap { width += Size.editorPrKeyCapGap + keyCapWidth() }
    return width
  }

  /// 字の色。
  private static func ink(_ kind: PrComposerButton.Kind, hovered: Bool) -> NSColor {
    switch kind {
    case .primary: Ink.onAccent
    case .secondary: Ink.textPrimary
    case .plain: hovered ? Ink.textPrimary : Ink.textSecondary
    }
  }

  /// 地の色（無ければ nil）。
  private static func ground(_ kind: PrComposerButton.Kind, hovered: Bool) -> NSColor? {
    switch kind {
    case .primary: Ink.accentPrimary
    case .secondary:
      Ink.surfaceInk.withAlphaComponent(
        hovered ? Theme.Opacity.editorPrButtonFillHover : Theme.Opacity.editorPrButtonFill)
    case .plain:
      hovered ? Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorTextButtonFill) : nil
    }
  }

  /// ボタン 1 つ（高さ 24・左右の余白 9・角丸 6・字 11.5）を左端 `left`・上端 `top` に置く。主は地が accent・字が accent の上の字の
  /// 色（semibold）で、字の後に ⌘↵ の札（高さ 15・左右の余白 4・角丸 5・地は黒の α .16）。副は `surfaceInk` の α .08 の地
  /// （ホバーで .13）と `textPrimary` の字。字だけのボタンは `textSecondary` の字（ホバーで α .08 の地と `textPrimary` の字）。
  /// 送信中のボタンは、字の前にスピナー（10 角）を置く。押せない姿は全体を薄める。
  private static func button(
    _ button: PrComposerButton, left: CGFloat, top: CGFloat, _ canvas: inout PrCommentCanvas
  ) {
    let state = canvas.state
    let content = content(button, state)
    let (label, spinner, keyCap) = (content.label, content.spinner, content.keyCap)
    let enabled = button.enabled
    let hovered = enabled && state.hovered == button.control
    let rect = CGRect(
      x: left, y: top, width: buttonWidth(button, state), height: Size.editorPrButton)
    if let ground = ground(button.kind, hovered: hovered) {
      canvas.elements.append(
        .box(
          ZoneBox(
            frame: rect, radius: .init(Size.editorPrButtonRadius),
            fill: canvas.enabled(ground, enabled))))
    }
    let font = font(button.kind)
    var x = rect.minX + Size.editorPrButtonPadX
    if spinner {
      let size = Size.editorPrSpinner
      canvas.elements.append(
        .image(
          ZoneImage(
            frame: CGRect(x: x, y: rect.midY - size / 2, width: size, height: size),
            image: PrCommentStyle.spinner(button.kind))))
      x += size + Size.editorPrSpinnerGap
    }
    let color = canvas.enabled(ink(button.kind, hovered: hovered), enabled)
    canvas.label(
      label, font: font, color: color, x: x,
      baseline: PrCommentStyle.baseline(top: rect.minY, height: rect.height, font: font))
    if keyCap {
      let width = keyCapWidth()
      let height = Size.editorPrKeyCap
      let cap = CGRect(
        x: rect.maxX - Size.editorPrButtonPadX - width, y: rect.midY - height / 2, width: width,
        height: height)
      canvas.elements.append(
        .box(
          ZoneBox(
            frame: cap, radius: .init(Size.editorPrKeyCapRadius),
            fill: canvas.enabled(
              NSColor.black.withAlphaComponent(Theme.Opacity.editorLargeButtonKeyCap), enabled))))
      let capFont = Fonts.editorPrThreadKeyCap
      canvas.label(
        keyCapLabel, font: capFont, color: color,
        x: cap.midX - PrCommentStyle.width(keyCapLabel, capFont) / 2,
        baseline: PrCommentStyle.baseline(top: cap.minY, height: height, font: capFont))
    }
    if enabled { canvas.button(button.control, rect) }
  }
}
