import AppKit

/// 差分のファイルの見出し（`DiffHeaderZone`）のトークン。
extension Theme.Typography {
  /// 差分のファイルの見出しのパス（mono 12。ファイル名は semibold）・状態の字（mono 10.5 semibold）・追加と削除の行数（mono 11）・
  /// コミット個別の戻りボタンの短縮 SHA（mono 11.5）。
  static let editorDiffHeaderPath = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  static let editorDiffHeaderName = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
  static let editorDiffHeaderBadge = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
  static let editorDiffHeaderLines = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorDiffHeaderBackSha = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
}

extension Theme.Layout {
  /// 差分のファイルの見出し。高さ（下端の hairline を含む）・部品の間・左の余白（Changes・PR）・右の余白・ファイルのアイコン・未保存の丸・
  /// 状態の字の幅・区切り線の高さとその左右の空き・一覧の折りたたみのトグル（一辺・角丸・シェブロンの一辺と線の太さ）。
  static let editorDiffHeader: CGFloat = 36
  static let editorDiffHeaderGap: CGFloat = 8
  static let editorDiffHeaderLeading: CGFloat = 12
  static let editorDiffHeaderLeadingPullRequest: CGFloat = 18
  static let editorDiffHeaderTrailing: CGFloat = 12
  static let editorDiffHeaderFileIcon: CGFloat = 14
  static let editorDiffHeaderDot: CGFloat = 7
  static let editorDiffHeaderBadge: CGFloat = 12
  static let editorDiffHeaderDivider: CGFloat = 16
  static let editorDiffHeaderDividerInset: CGFloat = 6
  static let editorDiffHeaderToggle: CGFloat = 18
  static let editorDiffHeaderToggleRadius: CGFloat = 4
  static let editorDiffHeaderChevron: CGFloat = 14
  static let editorDiffHeaderChevronStroke: CGFloat = 1.4
  /// 個別の見出しの「一覧」の左右の余白と、一覧の見出しのパスに乗ったときのファイル名の下線の、基線からの距離。
  static let editorDiffHeaderBackPadX: CGFloat = 6
  static let editorDiffHeaderUnderlineOffset: CGFloat = 2
  /// PR の見出しの「未解決 N」の吹き出しの印の一辺と、印と字の間。
  static let editorDiffHeaderUnresolvedGlyph: CGFloat = 12
  static let editorDiffHeaderUnresolvedGap: CGFloat = 3
  /// Changes 見出し右端のアイコンボタン列（ボタン寸法・角丸・アイコン・間隔・区切り線余白）と進捗リング。
  static let editorDiffHeaderActionGap: CGFloat = 4
  static let editorDiffHeaderActionDividerInset: CGFloat = 3
  static let editorDiffHeaderIconButtonWidth: CGFloat = 24
  static let editorDiffHeaderIconButtonHeight: CGFloat = 22
  static let editorDiffHeaderIconButtonRadius: CGFloat = 5
  static let editorDiffHeaderIconGlyph: CGFloat = 15
  static let editorDiffHeaderProgressBox: CGFloat = 20
  static let editorDiffHeaderProgressTrailing: CGFloat = 2
  static let editorDiffHeaderProgressSize: CGFloat = 16
  static let editorDiffHeaderProgressRadius: CGFloat = 5.5
  static let editorDiffHeaderProgressTrackStroke: CGFloat = 2
  static let editorDiffHeaderProgressFillStroke: CGFloat = 2.2
}

extension Theme.Opacity {
  /// 差分のファイルの見出しの地（`surfaceInk` の α）・下端の線と区切り線（hairline の α）。
  static let editorDiffHeaderGround: Double = 0.10
  static let editorDiffHeaderLine: Double = 0.14
  static let editorDiffHeaderDivider: Double = 0.15
  /// 全ステージ済み見出し面・見出しアイコンボタン各状態・進捗リングトラックの不透明度と混合比。
  static let editorDiffHeaderStagedMix: CGFloat = 0.14
  static let editorDiffHeaderStagedLine: CGFloat = 0.34
  static let editorDiffHeaderButtonHover: CGFloat = 0.10
  static let editorDiffHeaderStageFill: CGFloat = 0.08
  static let editorDiffHeaderStageHover: CGFloat = 0.26
  static let editorDiffHeaderStagedHoverBorder: CGFloat = 0.45
  static let editorDiffHeaderDiscardIcon: CGFloat = 0.72
  static let editorDiffHeaderDiscardHover: CGFloat = 0.16
  static let editorDiffHeaderProgressTrack: CGFloat = 0.18
}

extension Theme.Color {
  /// 全ステージ済み見出しの背景面と上下罫線。
  static let editorDiffHeaderStagedGround = editorMix(
    bgBase, accentPrimary, ratio: Theme.Opacity.editorDiffHeaderStagedMix)
  static let editorDiffHeaderStagedLine = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderStagedLine)
  /// 見出しアイコンボタンの各状態色。
  static let editorDiffHeaderButtonHover = surfaceInk.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderButtonHover)
  static let editorDiffHeaderStageFill = surfaceInk.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderStageFill)
  static let editorDiffHeaderStageHover = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderStageHover)
  static let editorDiffHeaderStagedHoverBorder = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderStagedHoverBorder)
  static let editorDiffHeaderDiscardIcon = editorMuted.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderDiscardIcon)
  static let editorDiffHeaderDiscardHover = danger.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderDiscardHover)
  /// 進捗リングの未完了トラック色。
  static let editorDiffHeaderProgressTrack = surfaceInk.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderProgressTrack)
}
