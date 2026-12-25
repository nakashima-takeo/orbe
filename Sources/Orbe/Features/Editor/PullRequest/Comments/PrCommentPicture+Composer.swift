import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

enum PrComposerHint {
  case publish
  case pendingReview(comments: Int?)
}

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

private struct HintStyle {
  let text: String
  let font: NSFont
  let color: NSColor
}

private struct ButtonContent {
  let label: String
  let spinner: Bool
  let keyCap: Bool
}

extension PrCommentPicture {
  struct Block {
    let placeholder: L10nKey?
    let hint: PrComposerHint?
    let buttons: [PrComposerButton]
    let opens: Bool
  }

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

  private static func hintDot(_ hint: PrComposerHint) -> CGFloat {
    guard case .pendingReview = hint else { return 0 }
    return Size.editorPrThreadDot + Size.editorPrHintDotGap
  }

  private static func hintWidth(_ hint: PrComposerHint, _ language: Language) -> CGFloat {
    let style = hintStyle(hint, language)
    return hintDot(hint) + PrCommentStyle.width(style.text, style.font)
  }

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

  private static func sendingKey(_ control: PrCommentControl) -> L10nKey? {
    guard case .reply(let delivery, _) = control else { return nil }
    return delivery == .published ? .editorPrThreadSending : .editorPrThreadAdding
  }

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

  private static func ink(_ kind: PrComposerButton.Kind, hovered: Bool) -> NSColor {
    switch kind {
    case .primary: Ink.onAccent
    case .secondary: Ink.textPrimary
    case .plain: hovered ? Ink.textPrimary : Ink.textSecondary
    }
  }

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
