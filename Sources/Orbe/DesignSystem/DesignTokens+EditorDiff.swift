import AppKit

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
}

extension Theme.Layout {
  /// diff の面の番号の列 1 つの最小の幅と、番号の右の余白（インライン・並列）、記号（＋ / −）の列の幅。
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
}

extension Theme.Opacity {
  /// diff の追加・削除の行の地の不透明度（構文色が地の上で読める濃さ）。
  static let editorDiffRow: CGFloat = 0.12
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
}

extension Theme.Color {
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
}
