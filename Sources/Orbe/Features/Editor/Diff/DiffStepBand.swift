import AppKit
import OrbeEditorCore

/// 3 層差分（すべての変更）の重なりブロックの飾り帯——上段見出し・下段見出し・ブロック下端線。
/// 言語・見せ方・編集可否ごとに 1 度だけ作り、同じ表示の構成の再適用を面側で no-op にする。
@MainActor
enum DiffStepBand {
  /// `SurfacePresentation.rowBands` の番号。
  nonisolated static let stagedCap = 0
  nonisolated static let unstagedCap = 1
  nonisolated static let blockEnd = 2

  private struct Key: Hashable {
    let language: Language
    let mode: EditorDiff.Mode
    let editable: Bool
  }

  /// 左面・インライン面用の帯列（見出し文字・アイコン付き）。
  static func bands(language: Language, mode: EditorDiff.Mode, editable: Bool) -> [RowBand] {
    let key = Key(language: language, mode: mode, editable: editable)
    if let cached = cache[key] { return cached }
    let built = build(language: language, mode: mode, editable: editable)
    cache[key] = built
    return built
  }

  /// 並列の右面用の帯列（左面と高さを揃えるだけ。描画は並列跨ぎ帯が左面から 1 本で描く）。
  static let plain: [RowBand] = [
    RowBand(height: Theme.Layout.editorDiffStepCap, background: .clear),
    RowBand(height: Theme.Layout.editorDiffStepCap, background: .clear),
    RowBand(height: Theme.Stroke.hairline, background: .clear),
  ]

  private static var cache: [Key: [RowBand]] = [:]

  private static func build(language: Language, mode: EditorDiff.Mode, editable: Bool) -> [RowBand]
  {
    let trailingKey: L10nKey =
      if !editable {
        .editorDiffStepReadOnly
      } else {
        mode == .side ? .editorDiffStepEditableSide : .editorDiffStepEditableInline
      }
    let staged = RowBand(
      height: Theme.Layout.editorDiffStepCap,
      background: Theme.Color.editorDiffStepStagedCapGround,
      topLine: RowBand.BandLine(
        color: Theme.Color.editorDiffStepStagedLine, width: Theme.Stroke.hairline),
      leadingBar: LeadingBar(
        width: Theme.Layout.editorDiffStepBar, color: Theme.Color.accentPrimary),
      leading: RowBand.Leading(
        inset: Theme.Layout.editorDiffStepLeading,
        icon: RowBand.Icon(
          image: DiffStepGlyph.check, size: Theme.Layout.editorDiffStepGlyph,
          spacing: Theme.Layout.editorDiffStepGlyphGap),
        title: RowBand.Label(
          text: L10n.string(.editorScmStaged, language), font: Theme.Typography.editorDiffStepTitle,
          color: Theme.Color.accentBright),
        subtitle: RowBand.Subtitle(
          label: RowBand.Label(
            text: L10n.string(.editorDiffStepStagedRange, language),
            font: Theme.Typography.editorDiffStepSubtitle, color: Theme.Color.editorMuted),
          spacing: Theme.Layout.editorDiffStepSubtitleGap)),
      trailing: RowBand.Trailing(
        inset: Theme.Layout.editorDiffStepTrailing,
        label: RowBand.Label(
          text: L10n.string(.editorDiffStepReadOnly, language),
          font: Theme.Typography.editorDiffStepTrailing, color: Theme.Color.editorMuted)))

    let unstaged = RowBand(
      height: Theme.Layout.editorDiffStepCap,
      background: Theme.Color.editorDiffStepUnstagedCapGround,
      topLine: RowBand.BandLine(
        color: Theme.Color.editorDiffStepStagedLine, width: Theme.Stroke.hairline,
        dash: RowBand.Dash(
          on: Theme.Layout.editorDiffStepDashOn, off: Theme.Layout.editorDiffStepDashOff)),
      leadingBar: LeadingBar(
        width: Theme.Layout.editorDiffStepBar, color: Theme.Color.editorDiffStepUnstagedBar),
      leading: RowBand.Leading(
        inset: Theme.Layout.editorDiffStepLeading,
        title: RowBand.Label(
          text: L10n.string(.editorDiffStepUnstaged, language),
          font: Theme.Typography.editorDiffStepTitle, color: Theme.Color.textSecondary),
        subtitle: RowBand.Subtitle(
          label: RowBand.Label(
            text: L10n.string(.editorDiffStepUnstagedRange, language),
            font: Theme.Typography.editorDiffStepSubtitle, color: Theme.Color.editorMuted),
          spacing: Theme.Layout.editorDiffStepSubtitleGap)),
      trailing: RowBand.Trailing(
        inset: Theme.Layout.editorDiffStepTrailing,
        label: RowBand.Label(
          text: L10n.string(trailingKey, language),
          font: Theme.Typography.editorDiffStepTrailing, color: Theme.Color.editorMuted)))

    let bottom = RowBand(
      height: Theme.Stroke.hairline, background: Theme.Color.editorDiffStepBlockBottomLine)
    return [staged, unstaged, bottom]
  }
}

/// 上段ステップ見出しのチェック小アイコン（viewBox 16×16 `M3.5 8.5 l3 3 6-7`・線 1.8・accentBright）。
@MainActor
private enum DiffStepGlyph {
  static let check: NSImage = {
    let side = Theme.Layout.editorDiffStepGlyph
    return NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
      let scale = rect.width / 16
      let path = NSBezierPath()
      path.move(to: CGPoint(x: 3.5 * scale, y: 8.5 * scale))
      path.line(to: CGPoint(x: 6.5 * scale, y: 11.5 * scale))
      path.line(to: CGPoint(x: 12.5 * scale, y: 4.5 * scale))
      path.lineWidth = Theme.Layout.editorDiffStepGlyphStroke * scale
      path.lineCapStyle = .round
      path.lineJoinStyle = .round
      Theme.Color.accentBright.setStroke()
      path.stroke()
      return true
    }
  }()
}
