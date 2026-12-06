import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// 区分の一覧の先頭の帯——面の並びが一覧の先頭の区画に描く絵。デザインの見本の `.prop-stream-group-head`: 高さ 30（下端の
/// 罫線を含む）・沈んだ背景・左 14 右 12・部品の間隔 8。区分の名前（sans 11.5 semibold。ステージ済みは accentBright）・ファイル数
/// （mono 11・editor.tertiary）・右寄せのテキストボタン——総件数が 1 以上なら「すべて表示」（空区分でも出す）、区分にファイルが
/// あれば続けて一括操作（「解除」、または「破棄」「ステージ」。入るファイルが無い一括操作は、左の列の区分の見出しと同じく押せない
/// 姿で置く）。ファイルが 0 なら、帯の下に空の一文（`.prop-empty-stream`。差分を表示できない理由の一文と同じ字と余白）を
/// 同じ絵に出す。中身は区分の中身から読み、区分の中身が変われば pane が描き直させる。
@MainActor
final class ScmListLead: SurfaceZone {
  /// 帯のボタンの識別。
  enum Action: Hashable {
    case showAll
    case bulk(ScmControl)
  }

  let section: ScmSection
  private let changes: () -> ScmChanges
  private let language: () -> Language
  private let perform: (ScmControl) -> Void
  private let showAll: () -> Void
  private var hovered: Action?
  /// 絵を描き直させる（一覧が置く）。
  var redraw: () -> Void = {}

  init(
    section: ScmSection, changes: @escaping () -> ScmChanges,
    language: @escaping () -> Language, perform: @escaping (ScmControl) -> Void,
    showAll: @escaping () -> Void
  ) {
    self.section = section
    self.changes = changes
    self.language = language
    self.perform = perform
    self.showAll = showAll
  }

  func picture(width: CGFloat) -> ZonePicture {
    let language = language()
    let current = changes()
    let files = current.files(in: section)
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
    let buttonsLeft = appendBandButtons(
      current, language: language, width: width, band: band, to: &elements)
    let labelLimit =
      buttonsLeft.map { $0 - Size.editorScmBandGap } ?? (width - Size.editorScmBandTrailing)
    appendBandLabels(
      fileCount: files.count, language: language, band: band, limit: labelLimit, to: &elements)
    guard files.isEmpty else {
      return ZonePicture(height: height, layers: [(.zero, ZoneLayer(elements: elements))])
    }
    let font = Fonts.editorDiffNotice
    let lineHeight = font.pointSize * Fonts.editorDiffNoticeLineHeight
    let empty = L10n.string(
      section == .staged ? .editorScmListEmptyStaged : .editorScmListEmptyChanges, language)
    appendLabel(
      ZoneTextRun(empty, font: font, color: Ink.editorMuted), x: Size.editorDiffNoticePadX,
      top: height + Size.editorDiffNoticePadY, height: lineHeight, to: &elements)
    let total = height + Size.editorDiffNoticePadY * 2 + lineHeight
    elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: 0, y: total - line, width: width, height: line),
          fill: Ink.editorDiffFoldLine)))
    return ZonePicture(height: total, layers: [(.zero, ZoneLayer(elements: elements))])
  }

  private func appendLabel(
    _ run: ZoneTextRun, x: CGFloat, top: CGFloat, height: CGFloat, to elements: inout [ZoneElement]
  ) {
    let baseline = PrCommentStyle.baseline(top: top, height: height, font: run.font)
    elements.append(.text(ZoneTextLine(origin: CGPoint(x: x, y: baseline), runs: [run])))
  }

  private func appendBandButtons(
    _ current: ScmChanges, language: Language, width: CGFloat, band: CGFloat,
    to elements: inout [ZoneElement]
  ) -> CGFloat? {
    var right = width - Size.editorScmBandTrailing
    var buttonsLeft: CGFloat?
    for button in buttons(current, language).reversed() {
      let buttonWidth = Self.width(of: button)
      let x = right - buttonWidth
      guard x >= Size.editorScmBandLeading else { break }
      let rect = CGRect(
        x: x, y: (band - Size.editorTextButton) / 2, width: buttonWidth,
        height: Size.editorTextButton)
      append(button, at: rect, to: &elements)
      buttonsLeft = x
      right = x - Size.editorScmBandGap
    }
    return buttonsLeft
  }

  private func appendBandLabels(
    fileCount: Int, language: Language, band: CGFloat, limit: CGFloat,
    to elements: inout [ZoneElement]
  ) {
    let leading = Size.editorScmBandLeading
    let gap = Size.editorScmBandGap
    let available = limit - leading
    guard available > 0 else { return }
    let title = L10n.string(
      section == .staged ? .editorScmListStaged : .editorScmListChanges, language)
    let titleInk = section == .staged ? Ink.accentBright : Ink.textPrimary
    let titleWidth = DiffHeaderPicture.width(title, Fonts.editorScmBand)
    let count = L10n.format(
      fileCount == 1 ? .editorScmListFilesOne : .editorScmListFilesOther, language, fileCount)
    let countWidth = DiffHeaderPicture.width(count, Fonts.editorScmBandCount)
    if titleWidth + gap + countWidth <= available {
      appendLabel(
        ZoneTextRun(title, font: Fonts.editorScmBand, color: titleInk), x: leading, top: 0,
        height: band, to: &elements)
      appendLabel(
        ZoneTextRun(count, font: Fonts.editorScmBandCount, color: Ink.editorTertiary),
        x: leading + titleWidth + gap, top: 0, height: band, to: &elements)
    } else if titleWidth <= available {
      appendLabel(
        ZoneTextRun(title, font: Fonts.editorScmBand, color: titleInk), x: leading, top: 0,
        height: band, to: &elements)
    } else {
      let truncated = Self.tailTruncated(title, font: Fonts.editorScmBand, width: available)
      if !truncated.isEmpty {
        appendLabel(
          ZoneTextRun(truncated, font: Fonts.editorScmBand, color: titleInk), x: leading, top: 0,
          height: band, to: &elements)
      }
    }
  }

  func zone(_ event: ZoneEvent) {
    switch event {
    case .entered(let id):
      hover(id.base as? Action)
    case .exited(let id):
      if hovered == id.base as? Action { hover(nil) }
    case .pressed(let id):
      switch id.base as? Action {
      case .showAll?: showAll()
      case .bulk(let control)?: perform(control)
      case nil: break
      }
    }
  }

  private func hover(_ action: Action?) {
    guard hovered != action else { return }
    hovered = action
    redraw()
  }

  // MARK: - テキストボタン

  private struct Button {
    let action: Action
    let title: String
    let glyph: EditorGlyphs.Glyph?
    /// 背景を付けた変種（「ステージ」。見本の `.gb.s`）。
    let filled: Bool
    /// 入るファイルがある（→ `ScmLayout.Bulk`）。
    let isEnabled: Bool
  }

  private func buttons(_ current: ScmChanges, _ language: Language) -> [Button] {
    var result: [Button] = []
    if !current.all.isEmpty {
      result.append(
        Button(
          action: .showAll, title: L10n.string(.editorScmBandShowAll, language), glyph: nil,
          filled: false, isEnabled: true))
    }
    guard !current.files(in: section).isEmpty else { return result }
    let bulk = ScmLayout.Bulk(current)
    switch section {
    case .staged:
      result.append(
        Button(
          action: .bulk(.unstageAll), title: L10n.string(.editorScmBandUnstage, language),
          glyph: EditorGlyphs.minus, filled: false, isEnabled: bulk.canUnstageAll))
    case .changes:
      result.append(
        Button(
          action: .bulk(.discardAll), title: L10n.string(.editorScmBandDiscard, language),
          glyph: EditorGlyphs.discard, filled: false, isEnabled: bulk.canDiscardAll))
      result.append(
        Button(
          action: .bulk(.stageAll), title: L10n.string(.editorScmBandStage, language),
          glyph: EditorGlyphs.plus, filled: true, isEnabled: bulk.canStageAll))
    }
    return result
  }

  private static func width(of button: Button) -> CGFloat {
    let icon = button.glyph == nil ? 0 : Size.editorScmBandGlyph + Size.editorTextButtonGap
    return Size.editorTextButtonPadX * 2 + icon
      + DiffHeaderPicture.width(button.title, Fonts.editorTextButton)
  }

  /// `string` が幅 `width` に収まらなければ末尾を省いて「…」を付ける（書記素クラスタ境界で切る）。
  /// 1 字も残せなければ「…」だけ、「…」も収まらなければ空文字列。
  private static func tailTruncated(_ string: String, font: NSFont, width: CGFloat) -> String {
    guard DiffHeaderPicture.width(string, font) > width else { return string }
    let ends = Array(string.indices.dropFirst())
    let fits = { (count: Int) in
      DiffHeaderPicture.width(String(string[..<ends[count - 1]]) + "…", font) <= width
    }
    var low = 0
    var high = ends.count
    while low < high {
      let mid = (low + high + 1) / 2
      if fits(mid) { low = mid } else { high = mid - 1 }
    }
    if low > 0 { return String(string[..<ends[low - 1]]) + "…" }
    return DiffHeaderPicture.width("…", font) <= width ? "…" : ""
  }

  /// テキストボタン（高さ 22・左右 7・角丸 6・任意のアイコン 12 と間隔 5・文字 11.5。通常時は text.secondary、ホバー時は背景
  /// `surfaceInk` .08 と text.primary。背景を付けた変種は、いつも背景 .08 と text.primary で、ホバー時は背景 .12）。押せない姿は
  /// 全体を `Opacity.disabled` に薄め、ホバーしても姿を変えず、押す場所を置かない。
  private func append(_ button: Button, at rect: CGRect, to elements: inout [ZoneElement]) {
    let lit = button.isEnabled && hovered == button.action
    let fill: Double? =
      button.filled
      ? (lit ? Theme.Opacity.editorTextButtonFillHover : Theme.Opacity.editorTextButtonFill)
      : (lit ? Theme.Opacity.editorTextButtonFill : nil)
    if let fill {
      elements.append(
        .box(
          ZoneBox(
            frame: rect, radius: .init(Size.editorTextButtonRadius),
            fill: Self.look(Ink.surfaceInk.withAlphaComponent(fill), button.isEnabled))))
    }
    let look = Look(strong: lit || button.filled, enabled: button.isEnabled)
    var x = rect.minX + Size.editorTextButtonPadX
    if let glyph = button.glyph, case .bulk(let control) = button.action {
      let size = Size.editorScmBandGlyph
      elements.append(
        .image(
          ZoneImage(
            frame: CGRect(x: x, y: rect.midY - size / 2, width: size, height: size),
            image: Self.image(control, glyph: glyph, look))))
      x += size + Size.editorTextButtonGap
    }
    let font = Fonts.editorTextButton
    let baseline = PrCommentStyle.baseline(top: rect.minY, height: rect.height, font: font)
    let run = ZoneTextRun(button.title, font: font, color: look.ink)
    elements.append(.text(ZoneTextLine(origin: CGPoint(x: x, y: baseline), runs: [run])))
    if button.isEnabled { elements.append(.button(ZoneButton(id: button.action, frame: rect))) }
  }

  /// ボタンのアイコンと文字の色の組。
  private struct Look: Hashable {
    let strong: Bool
    let enabled: Bool

    var ink: NSColor { ScmListLead.look(strong ? Ink.textPrimary : Ink.textSecondary, enabled) }
  }

  private nonisolated static func look(_ color: NSColor, _ enabled: Bool) -> NSColor {
    enabled ? color : EditorStyle.scaledAlpha(color, Theme.Opacity.disabled)
  }

  /// アイコンの画像（テキスト面は同じ参照の画像を描いたものとして使い回すので、ボタンと色ごとに 1 度だけ作る）。
  private static var images: [ScmControl: [Look: NSImage]] = [:]

  private static func image(
    _ control: ScmControl, glyph: EditorGlyphs.Glyph, _ look: Look
  ) -> NSImage {
    if let image = images[control]?[look] { return image }
    let image = EditorGlyphs.image(glyph, size: Size.editorScmBandGlyph, color: look.ink)
    images[control, default: [:]][look] = image
    return image
  }
}
