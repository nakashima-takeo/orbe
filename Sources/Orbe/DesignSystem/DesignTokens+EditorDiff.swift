import AppKit
import OrbeEditorCore

/// diff の本体（並列とインラインの面）と、畳んだ未変更行の帯（`DiffFoldBand`）と、表示できない理由の一文（`DiffNoticeZone`）の
/// トークン。色は `Theme.Color.editorDiff…`。
extension Theme.Typography {
  /// diff の畳んだ未変更行の帯の字（sans 11.5）。
  static let editorDiffFold = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  /// diff を表示できない理由の一文（sans 12）と、その行の高さ（字の大きさの倍率）。
  static let editorDiffNotice = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorDiffNoticeLineHeight: CGFloat = 1.5
  /// 3 層差分の重なりステップ見出し——主見出し（sans 10.5 semibold）・副題（sans 10.5 regular）・右端注記（sans 10 regular）。
  static let editorDiffStepTitle = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
  static let editorDiffStepSubtitle = NSFont.systemFont(ofSize: 10.5, weight: .regular)
  static let editorDiffStepTrailing = NSFont.systemFont(ofSize: 10, weight: .regular)
  /// 行選択バナーの文（sans 11.5 medium）と主ボタン（sans 11.5 semibold）。
  static let editorDiffSelectionBanner = NSFont.systemFont(ofSize: 11.5, weight: .medium)
  static let editorDiffSelectionBannerPrimary = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
}

extension Theme.Layout {
  /// diff の面の番号の列 1 つの最小の幅と、番号の右の余白（インライン・並列）、記号（＋ / − / ±）の列の幅。
  static let editorDiffNumber: CGFloat = 44
  static let editorDiffNumberTrailingInline: CGFloat = 6
  static let editorDiffNumberTrailingSide: CGFloat = 8
  static let editorDiffSign: CGFloat = 18
  /// 並列の diff の、左右を揃えるための空きの斜線——線の太さと、線から次の線までの間隔（線に直角の向きに測る）。
  static let editorDiffHatchLine: CGFloat = 1
  static let editorDiffHatchSpacing: CGFloat = 6
  /// diff を並列で見せる本体の幅の下限（これ未満はインライン）。
  static let editorDiffSideWidth: CGFloat = 1000
  /// 並列の diff の、左右の面の境（hairline）に置くドラッグの当たりの幅。
  static let editorDiffDividerHandle: CGFloat = 9
  /// diff の畳んだ未変更行の帯——高さ（上下の線を含む）・アイコンの左の余白・アイコンの大きさと線の太さ・アイコンから字
  /// までの空き（見本の間 6 と字のボタンの左の余白 7）。
  static let editorDiffFold: CGFloat = 22
  static let editorDiffFoldLeading: CGFloat = 22
  static let editorDiffFoldGlyph: CGFloat = 14
  static let editorDiffFoldGlyphStroke: CGFloat = 1.4
  static let editorDiffFoldLabelInset: CGFloat = 13
  /// diff を表示できない理由の一文の、上下と左右の余白。
  static let editorDiffNoticePadY: CGFloat = 16
  static let editorDiffNoticePadX: CGFloat = 18
  /// 一覧の diff の、まだ用意していないファイルの区画の高さの見積もり。
  static let editorDiffEstimate: CGFloat = 240
  /// 3 層差分の重なりステップ見出しと縦バー——見出し高さ・左バー幅・左右余白・チェックアイコンの一辺と線幅・
  /// アイコンと主見出しの間隔・主見出しと副題の間隔・下段上線の破線の線と空き。
  static let editorDiffStepCap: CGFloat = 20
  static let editorDiffStepBar: CGFloat = 3
  static let editorDiffStepLeading: CGFloat = 16
  static let editorDiffStepTrailing: CGFloat = 12
  static let editorDiffStepGlyph: CGFloat = 12
  static let editorDiffStepGlyphStroke: CGFloat = 1.8
  static let editorDiffStepGlyphGap: CGFloat = 6
  static let editorDiffStepSubtitleGap: CGFloat = 8
  static let editorDiffStepDashOn: CGFloat = 3
  static let editorDiffStepDashOff: CGFloat = 3
  /// 操作ガター（幅・ボタン寸法・間隔・角丸・アイコン一辺）と行選択バナー（高さ・左右余白・部品間隔）。
  static let editorDiffActionGutter: CGFloat = 52
  static let editorDiffGutterButtonWidth: CGFloat = 20
  static let editorDiffGutterButtonHeight: CGFloat = 18
  static let editorDiffGutterButtonGap: CGFloat = 4
  static let editorDiffGutterButtonRadius: CGFloat = 4
  static let editorDiffGutterIcon: CGFloat = 14
  static let editorDiffSelectionBanner: CGFloat = 32
  static let editorDiffSelectionBannerPadX: CGFloat = 14
  static let editorDiffSelectionBannerGap: CGFloat = 8
}

extension Theme.Opacity {
  /// diff の追加・削除の行の地の不透明度（構文色が地の上で読める濃さ）。
  static let editorDiffRow: CGFloat = 0.12
  /// 並列の diff の、変わった字の地の不透明度（行の地に重ねる）。
  static let editorDiffCharacter: CGFloat = 0.20
  /// インラインの diff の、変わった字の地の不透明度（まとまった行には行の地が無く、これだけで見分ける）。
  static let editorDiffInlineCharacter: CGFloat = 0.30
  /// 並列の diff の、左右を揃えるための空きの斜線の不透明度と、並列の 2 面の境（hairline の α）。
  static let editorDiffHatch: CGFloat = 0.3
  static let editorDiffDivider: Double = 0.07
  /// 3 層差分の重なり上段（ステージ済み）の下地・見出し地・境界線（accent の α）と、上段追加/削除行の不透明度。
  static let editorDiffStepStagedGroundLight: CGFloat = 0.065
  static let editorDiffStepStagedGroundDark: CGFloat = 0.075
  static let editorDiffStepStagedCapLight: CGFloat = 0.12
  static let editorDiffStepStagedCapDark: CGFloat = 0.13
  static let editorDiffStepStagedLine: CGFloat = 0.26
  static let editorDiffStepStagedRow: CGFloat = 0.10
  /// 3 層差分の重なり下段（未ステージ）の見出し地と左バー（`surfaceInk` の α）。
  static let editorDiffStepUnstagedCap: CGFloat = 0.035
  static let editorDiffStepUnstagedBar: CGFloat = 0.22
  /// ステージ済みハンクの微かな下地・操作ガター各状態・変更行選択・選択バナーの不透明度と混合比。
  static let editorDiffStagedHunk: CGFloat = 0.024
  static let editorDiffGutterStagedFill: CGFloat = 0.14
  static let editorDiffGutterSelectedFill: CGFloat = 0.22
  static let editorDiffGutterAccentLine: CGFloat = 0.28
  static let editorDiffGutterResizeHighlight: CGFloat = 0.55
  static let editorDiffGutterStageFill: CGFloat = 0.09
  static let editorDiffGutterStageBorder: CGFloat = 0.08
  static let editorDiffGutterDiscardIcon: CGFloat = 0.72
  static let editorDiffGutterDiscardHover: CGFloat = 0.16
  static let editorDiffGutterUnstageHoverMix: CGFloat = 0.28
  static let editorDiffGutterUnstageHoverBorder: CGFloat = 0.55
  static let editorDiffNumberSelectHover: CGFloat = 0.14
  static let editorDiffSelectedRowOverlay: CGFloat = 0.16
  static let editorDiffSelectionBannerMix: CGFloat = 0.18
  static let editorDiffSelectionBannerLine: CGFloat = 0.45
}

extension Theme.Color {
  /// 並列の diff の、増えた字と消えた字の地。
  static let editorDiffAddedCharacter = diffAdded.withAlphaComponent(
    Theme.Opacity.editorDiffCharacter)
  static let editorDiffRemovedCharacter = diffRemoved.withAlphaComponent(
    Theme.Opacity.editorDiffCharacter)
  /// インラインの diff の、増えた字と消えた字の地。
  static let editorDiffInlineAddedCharacter = diffAdded.withAlphaComponent(
    Theme.Opacity.editorDiffInlineCharacter)
  static let editorDiffInlineRemovedCharacter = diffRemoved.withAlphaComponent(
    Theme.Opacity.editorDiffInlineCharacter)
  /// 変わった字の地の上でコントラスト比が 3:1 を下回る構文の色の代わり（色相と彩度は構文の色のまま、明るさだけを変えた色）。
  static let editorDiffCharacterComment = editorPerAppearance(
    light: editorHex(0x6e6782), dark: editorHex(0xa49fad))
  static let editorDiffCharacterType = editorPerAppearance(
    light: editorHex(0x157b66), dark: syntaxType)
  static let editorDiffCharacterString = editorPerAppearance(
    light: editorHex(0xac5429), dark: syntaxString)
  static let editorDiffCharacterVariable = editorPerAppearance(
    light: editorHex(0x2671ae), dark: syntaxVariable)
  static let editorDiffCharacterRoles: [SyntaxRole: NSColor] = [
    .comment: editorDiffCharacterComment, .type: editorDiffCharacterType,
    .string: editorDiffCharacterString, .variable: editorDiffCharacterVariable,
  ]
  /// 3 層差分の重なり上段（ステージ済み）の下地・見出し地・境界線。
  static let editorDiffStepStagedGround = editorPerAppearance(
    light: accentPrimary.withAlphaComponent(Theme.Opacity.editorDiffStepStagedGroundLight),
    dark: accentPrimary.withAlphaComponent(Theme.Opacity.editorDiffStepStagedGroundDark))
  static let editorDiffStepStagedCapGround = editorPerAppearance(
    light: accentPrimary.withAlphaComponent(Theme.Opacity.editorDiffStepStagedCapLight),
    dark: accentPrimary.withAlphaComponent(Theme.Opacity.editorDiffStepStagedCapDark))
  static let editorDiffStepStagedLine = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffStepStagedLine)
  /// 3 層差分の重なり上段の追加・削除行の地。
  static let editorDiffStepStagedAddedRow = diffAdded.withAlphaComponent(
    Theme.Opacity.editorDiffStepStagedRow)
  static let editorDiffStepStagedRemovedRow = diffRemoved.withAlphaComponent(
    Theme.Opacity.editorDiffStepStagedRow)
  /// 3 層差分の重なり下段（未ステージ）の見出し地と左端バー。
  static let editorDiffStepUnstagedCapGround = surfaceInk.withAlphaComponent(
    Theme.Opacity.editorDiffStepUnstagedCap)
  static let editorDiffStepUnstagedBar = surfaceInk.withAlphaComponent(
    Theme.Opacity.editorDiffStepUnstagedBar)
  /// 3 層差分の重なりブロック下端線（見出し下端線と同じ hairline の濃さ）。
  static let editorDiffStepBlockBottomLine = editorPerAppearance(
    light: borderInk.withAlphaComponent(
      Theme.Opacity.editorDiffHeaderLine * Theme.Opacity.editorHairlineLight),
    dark: borderInk.withAlphaComponent(Theme.Opacity.editorDiffHeaderLine))
  /// ステージ済みハンクの微かな面下地。
  static let editorDiffStagedHunkGround = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffStagedHunk)
  /// 操作ガターの罫線・並列リサイズ強調・ステージ済み塗り・選択塗り・アクセント罫線。
  static let editorDiffGutterLine = surface1
  static let editorDiffGutterResizeHighlight = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffGutterResizeHighlight)
  static let editorDiffGutterStagedFill = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffGutterStagedFill)
  static let editorDiffGutterSelectedFill = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffGutterSelectedFill)
  static let editorDiffGutterAccentLine = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffGutterAccentLine)
  /// 操作ガターボタンの色（ステージ・破棄・ステージ解除ホバー）。
  static let editorDiffGutterStageFill = surfaceInk.withAlphaComponent(
    Theme.Opacity.editorDiffGutterStageFill)
  static let editorDiffGutterStageBorder = surfaceInk.withAlphaComponent(
    Theme.Opacity.editorDiffGutterStageBorder)
  static let editorDiffGutterDiscardIcon = editorMuted.withAlphaComponent(
    Theme.Opacity.editorDiffGutterDiscardIcon)
  static let editorDiffGutterDiscardHover = danger.withAlphaComponent(
    Theme.Opacity.editorDiffGutterDiscardHover)
  static let editorDiffGutterUnstageHover = editorMix(
    bgBase, accentPrimary, ratio: Theme.Opacity.editorDiffGutterUnstageHoverMix)
  static let editorDiffGutterUnstageHoverBorder = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffGutterUnstageHoverBorder)
  /// 変更行の番号ホバー・選択行の重ね塗りと番号背景・番号文字色。
  static let editorDiffNumberSelectHover = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffNumberSelectHover)
  static let editorDiffSelectedRowOverlay = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffSelectedRowOverlay)
  static let editorDiffSelectedNumberBackground = accentPrimary
  static let editorDiffSelectedNumberText = onAccent
  /// 行選択バナーの背景と下端線。
  static let editorDiffSelectionBannerGround = editorMix(
    bgBase, accentPrimary, ratio: Theme.Opacity.editorDiffSelectionBannerMix)
  static let editorDiffSelectionBannerLine = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffSelectionBannerLine)
}
