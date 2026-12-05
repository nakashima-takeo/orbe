import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// 区分の一覧の先頭の帯——面の並びが一覧の先頭の区画に描く絵。デザインの見本の `.prop-stream-group-head`: 高さ 30（下端の
/// 罫線を含む）・沈んだ背景・左 14 右 12・部品の間隔 8。区分の名前（sans 11.5 semibold。ステージ済みは accentBright）・ファイル数
/// （mono 11・editor.tertiary）・右寄せの一括操作のテキストボタン（ステージ済みは「解除」、変更は「破棄」「ステージ」。ファイルが 0
/// なら表示しない）。ファイルが 0 なら、帯の下に空の一文（`.prop-empty-stream`。差分を表示できない理由の一文と同じ字と余白）を
/// 同じ絵に出す。中身は区分の中身から読み、区分の中身が変われば pane が描き直させる。押下はソース管理パネルの一括操作の入口へ
/// 渡す。
@MainActor
final class ScmListLead: SurfaceZone {
  let section: ScmSection
  private let changes: () -> ScmChanges
  private let language: () -> Language
  private let perform: (ScmControl) -> Void
  private var hovered: ScmControl?
  /// 絵を描き直させる（一覧が置く）。
  var redraw: () -> Void = {}

  init(
    section: ScmSection, changes: @escaping () -> ScmChanges,
    language: @escaping () -> Language, perform: @escaping (ScmControl) -> Void
  ) {
    self.section = section
    self.changes = changes
    self.language = language
    self.perform = perform
  }

  func picture(width: CGFloat) -> ZonePicture {
    let language = language()
    let files = changes().files(in: section)
    let height = Size.editorScmBand
    let line = Theme.Stroke.hairline
    let band = height - line
    var elements: [ZoneElement] = [
      .box(
        ZoneBox(
          frame: CGRect(x: 0, y: 0, width: width, height: band), fill: Ink.editorDiffFoldGround)),
      .box(
        ZoneBox(
          frame: CGRect(x: 0, y: band, width: width, height: line), fill: Ink.editorDiffFoldLine)),
    ]
    func label(_ run: ZoneTextRun, x: CGFloat, top: CGFloat, height: CGFloat) {
      let baseline = PrCommentStyle.baseline(top: top, height: height, font: run.font)
      elements.append(.text(ZoneTextLine(origin: CGPoint(x: x, y: baseline), runs: [run])))
    }
    var x = Size.editorScmBandLeading
    let title = L10n.string(
      section == .staged ? .editorScmListStaged : .editorScmListChanges, language)
    let titleInk = section == .staged ? Ink.accentBright : Ink.textPrimary
    label(
      ZoneTextRun(title, font: Fonts.editorScmBand, color: titleInk), x: x, top: 0, height: band)
    x += DiffHeaderPicture.width(title, Fonts.editorScmBand) + Size.editorScmBandGap
    let count = L10n.format(
      files.count == 1 ? .editorScmListFilesOne : .editorScmListFilesOther, language, files.count)
    label(
      ZoneTextRun(count, font: Fonts.editorScmBandCount, color: Ink.editorTertiary), x: x, top: 0,
      height: band)
    var right = width - Size.editorScmBandTrailing
    for button in files.isEmpty ? [] : buttons(language).reversed() {
      let buttonWidth = Self.width(of: button)
      right -= buttonWidth
      let rect = CGRect(
        x: right, y: (band - Size.editorTextButton) / 2, width: buttonWidth,
        height: Size.editorTextButton)
      append(button, at: rect, to: &elements)
      right -= Size.editorScmBandGap
    }
    guard files.isEmpty else {
      return ZonePicture(height: height, layers: [(.zero, ZoneLayer(elements: elements))])
    }
    let font = Fonts.editorDiffNotice
    let lineHeight = font.pointSize * Fonts.editorDiffNoticeLineHeight
    let empty = L10n.string(
      section == .staged ? .editorScmListEmptyStaged : .editorScmListEmptyChanges, language)
    label(
      ZoneTextRun(empty, font: font, color: Ink.editorMuted), x: Size.editorDiffNoticePadX,
      top: height + Size.editorDiffNoticePadY, height: lineHeight)
    let total = height + Size.editorDiffNoticePadY * 2 + lineHeight
    elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: 0, y: total - line, width: width, height: line),
          fill: Ink.editorDiffFoldLine)))
    return ZonePicture(height: total, layers: [(.zero, ZoneLayer(elements: elements))])
  }

  func zone(_ event: ZoneEvent) {
    switch event {
    case .entered(let id):
      hover(id.base as? ScmControl)
    case .exited(let id):
      if hovered == id.base as? ScmControl { hover(nil) }
    case .pressed(let id):
      if let control = id.base as? ScmControl { perform(control) }
    }
  }

  private func hover(_ control: ScmControl?) {
    guard hovered != control else { return }
    hovered = control
    redraw()
  }

  // MARK: - テキストボタン

  private struct Button {
    let control: ScmControl
    let title: String
    let glyph: EditorGlyphs.Glyph
    /// 背景を付けた変種（「ステージ」。見本の `.gb.s`）。
    let filled: Bool
  }

  private func buttons(_ language: Language) -> [Button] {
    switch section {
    case .staged:
      [
        Button(
          control: .unstageAll, title: L10n.string(.editorScmBandUnstage, language),
          glyph: EditorGlyphs.minus, filled: false)
      ]
    case .changes:
      [
        Button(
          control: .discardAll, title: L10n.string(.editorScmBandDiscard, language),
          glyph: EditorGlyphs.discard, filled: false),
        Button(
          control: .stageAll, title: L10n.string(.editorScmBandStage, language),
          glyph: EditorGlyphs.plus, filled: true),
      ]
    }
  }

  private static func width(of button: Button) -> CGFloat {
    Size.editorTextButtonPadX * 2 + Size.editorScmBandGlyph + Size.editorTextButtonGap
      + DiffHeaderPicture.width(button.title, Fonts.editorTextButton)
  }

  /// テキストボタン（高さ 22・左右 7・角丸 6・アイコン 12 と間隔 5・文字 11.5。通常時は text.secondary、ホバー時は背景 `surfaceInk` .08 と
  /// text.primary。背景を付けた変種は、いつも背景 .08 と text.primary で、ホバー時は背景 .12）。
  private func append(_ button: Button, at rect: CGRect, to elements: inout [ZoneElement]) {
    let lit = hovered == button.control
    let fill: Double? =
      button.filled
      ? (lit ? Theme.Opacity.editorTextButtonFillHover : Theme.Opacity.editorTextButtonFill)
      : (lit ? Theme.Opacity.editorTextButtonFill : nil)
    if let fill {
      elements.append(
        .box(
          ZoneBox(
            frame: rect, radius: .init(Size.editorTextButtonRadius),
            fill: Ink.surfaceInk.withAlphaComponent(fill))))
    }
    let strong = lit || button.filled
    let glyph = Size.editorScmBandGlyph
    var x = rect.minX + Size.editorTextButtonPadX
    elements.append(
      .image(
        ZoneImage(
          frame: CGRect(x: x, y: rect.midY - glyph / 2, width: glyph, height: glyph),
          image: Self.image(button, strong: strong))))
    x += glyph + Size.editorTextButtonGap
    let font = Fonts.editorTextButton
    let baseline = PrCommentStyle.baseline(top: rect.minY, height: rect.height, font: font)
    let run = ZoneTextRun(
      button.title, font: font, color: strong ? Ink.textPrimary : Ink.textSecondary)
    elements.append(.text(ZoneTextLine(origin: CGPoint(x: x, y: baseline), runs: [run])))
    elements.append(.button(ZoneButton(id: button.control, frame: rect)))
  }

  /// アイコンの画像（テキスト面は同じ参照の画像を描いたものとして使い回すので、ボタンと色ごとに 1 度だけ作る）。
  private static var images: [ScmControl: [Bool: NSImage]] = [:]

  private static func image(_ button: Button, strong: Bool) -> NSImage {
    if let image = images[button.control]?[strong] { return image }
    let image = EditorGlyphs.image(
      button.glyph, size: Size.editorScmBandGlyph,
      color: strong ? Ink.textPrimary : Ink.textSecondary)
    images[button.control, default: [:]][strong] = image
    return image
  }
}
