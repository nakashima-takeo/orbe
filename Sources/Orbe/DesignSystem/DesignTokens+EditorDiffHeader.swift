import AppKit

/// 差分のファイルの見出し（`DiffHeaderZone`）のトークン。
extension Theme.Typography {
  /// 差分のファイルの見出しのパス（mono 12。ファイル名は semibold）・状態の字（mono 10.5 semibold）・追加と削除の行数（mono 11）。
  static let editorDiffHeaderPath = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  static let editorDiffHeaderName = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
  static let editorDiffHeaderBadge = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
  static let editorDiffHeaderLines = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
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
}

extension Theme.Opacity {
  /// 差分のファイルの見出しの地（`surfaceInk` の α）・下端の線と区切り線（hairline の α）。
  static let editorDiffHeaderGround: Double = 0.10
  static let editorDiffHeaderLine: Double = 0.14
  static let editorDiffHeaderDivider: Double = 0.15
}
