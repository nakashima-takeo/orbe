import AppKit

/// コミット一覧・コミット概要・変更タブ下部の未 push コミットのトークン。
extension Theme.Typography {
  /// コミット一覧の行——題（sans 12.5。表示中は medium）・メタ（mono 10.5）・ref 札（mono 10）・
  /// 子ファイル名（sans 12）・短縮ディレクトリ（mono 11）・状態の字（mono 10.5 semibold）・
  /// 子注記（sans 11）・「さらに表示」（sans 11.5）。
  static let editorCommitRowTitle = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorCommitRowTitleActive = NSFont.systemFont(ofSize: 12.5, weight: .medium)
  static let editorCommitRowMeta = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let editorCommitRowRef = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
  static let editorCommitRowFile = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorCommitRowDirectory = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorCommitRowBadge = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
  static let editorCommitRowNote = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let editorCommitRowMore = NSFont.systemFont(ofSize: 11.5, weight: .regular)

  /// コミット概要——メタ帯（mono 11.5）・合計行数（mono 11）・頭文字アバター（sans 9 semibold）・
  /// 題（sans 19 semibold。行高 1.3・字間 -0.01em）・本文（sans 12.5。行高 1.6）・
  /// マージ注記（sans 11.5 と親 SHA mono 11.5）・状態カード（見出し sans 13.5 semibold・本文 sans 12.5 行高 1.5）。
  static let editorCommitOverviewMeta = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let editorCommitOverviewLines = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorCommitOverviewAvatar = NSFont.systemFont(ofSize: 9, weight: .semibold)
  static let editorCommitOverviewTitle = NSFont.systemFont(ofSize: 19, weight: .semibold)
  static let editorCommitOverviewTitleLineHeight: CGFloat = 1.3
  static let editorCommitOverviewTitleTracking: CGFloat = -0.19
  static let editorCommitOverviewBody = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorCommitOverviewBodyLineHeight: CGFloat = 1.6
  static let editorCommitOverviewMergeNote = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorCommitOverviewMergeSha = NSFont.monospacedSystemFont(
    ofSize: 11.5, weight: .regular)
  static let editorCommitOverviewStateTitle = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
  static let editorCommitOverviewStateBody = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorCommitOverviewStateBodyLineHeight: CGFloat = 1.5

  /// 変更タブ下部の未 push コミット——見出し（mono 10・字間 0.06em）・題（sans 12）・短縮 SHA（mono 10.5）。
  static let editorScmUnpushedHeading = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
  static let editorScmUnpushedHeadingTracking: CGFloat = 0.6
  static let editorScmUnpushedTitle = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorScmUnpushedSha = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
}

extension Theme.Layout {
  /// コミット一覧の行——外側余白 6・2 段コミット行 44・ref 札あり 3 段 63・子行 20・「さらに表示」24・
  /// 縦線と点の列 14・点 8（上 9・中抜き線幅 1.5）・ref 札（高さ 16・左右 6・角丸 4・印 10）。
  static let editorCommitListInset: CGFloat = 6
  static let editorCommitRowHeight: CGFloat = 44
  static let editorCommitRowWithRefsHeight: CGFloat = 63
  static let editorCommitChildRow: CGFloat = 20
  static let editorCommitMoreRow: CGFloat = 24
  static let editorCommitGuide: CGFloat = 14
  static let editorCommitColumnPad: CGFloat = 4
  static let editorCommitTrailingPad: CGFloat = 8
  static let editorCommitDot: CGFloat = 8
  static let editorCommitDotTop: CGFloat = 9
  static let editorCommitDotStroke: CGFloat = 1.5
  static let editorCommitTitleTop: CGFloat = 5
  static let editorCommitMetaGap: CGFloat = 1
  static let editorCommitRefTop: CGFloat = 3
  static let editorCommitRefHeight: CGFloat = 16
  static let editorCommitRefPadX: CGFloat = 6
  static let editorCommitRefRadius: CGFloat = 4
  static let editorCommitRefGlyph: CGFloat = 10
  static let editorCommitRefGlyphGap: CGFloat = 4
  static let editorCommitRefGap: CGFloat = 4
  static let editorCommitFileGap: CGFloat = 6
  static let editorCommitFileBadge: CGFloat = 12
  static let editorCommitNoteLeadingOffset: CGFloat = 6

  /// コミット概要——最大幅 940・余白（上 16・右 24・下 14・左 22）・メタ帯（高さ 20・間 8）・SHA 札（左右 7・角丸 5）・
  /// アバター 16（間 6）・合計行数の間 6・題の上 8・本文の上 6・マージ注記（上 10・上下 5・左右 10・角丸 7）・
  /// 状態カード（上 10・最大幅 560・上下 20・左右 22・角丸 10・段間 4・ボタンの上 10・再読込印 12）。
  static let editorCommitOverviewMaxWidth: CGFloat = 940
  static let editorCommitOverviewTop: CGFloat = 16
  static let editorCommitOverviewTrailing: CGFloat = 24
  static let editorCommitOverviewBottom: CGFloat = 14
  static let editorCommitOverviewLeading: CGFloat = 22
  static let editorCommitOverviewMetaHeight: CGFloat = 20
  static let editorCommitOverviewMetaGap: CGFloat = 8
  static let editorCommitOverviewShaPadX: CGFloat = 7
  static let editorCommitOverviewShaRadius: CGFloat = 5
  static let editorCommitOverviewAvatar: CGFloat = 16
  static let editorCommitOverviewAvatarGap: CGFloat = 6
  static let editorCommitOverviewLinesGap: CGFloat = 6
  static let editorCommitOverviewTitleTop: CGFloat = 8
  static let editorCommitOverviewBodyTop: CGFloat = 6
  static let editorCommitOverviewMergeNoteTop: CGFloat = 10
  static let editorCommitOverviewMergeNotePadY: CGFloat = 5
  static let editorCommitOverviewMergeNotePadX: CGFloat = 10
  static let editorCommitOverviewMergeNoteRadius: CGFloat = 7
  static let editorCommitOverviewStateTop: CGFloat = 10
  static let editorCommitOverviewStateMaxWidth: CGFloat = 560
  static let editorCommitOverviewStatePadY: CGFloat = 20
  static let editorCommitOverviewStatePadX: CGFloat = 22
  static let editorCommitOverviewStateRadius: CGFloat = 10
  static let editorCommitOverviewStateGap: CGFloat = 4
  static let editorCommitOverviewStateButtonTop: CGFloat = 10
  static let editorCommitOverviewStateGlyph: CGFloat = 12

  /// 変更タブ下部の未 push コミット——余白（上 10・左右 12・下 12）・見出し下 4・行高 22・左右 4・角丸 5・
  /// 点 7・間 8・最大表示行数 4。
  static let editorScmUnpushedPadTop: CGFloat = 10
  static let editorScmUnpushedPadX: CGFloat = 12
  static let editorScmUnpushedPadBottom: CGFloat = 12
  static let editorScmUnpushedHeadingBottom: CGFloat = 4
  static let editorScmUnpushedRow: CGFloat = 22
  static let editorScmUnpushedRowPadX: CGFloat = 4
  static let editorScmUnpushedRowRadius: CGFloat = 5
  static let editorScmUnpushedDot: CGFloat = 7
  static let editorScmUnpushedRowGap: CGFloat = 8
  static let editorScmUnpushedMaxVisibleRows = 4
}

extension Theme.Opacity {
  /// コミット一覧の縦線（hairline の α）・ホバー（fill の α）・ref 札の地（local は accentPrimary・remote は surfaceInk）。
  static let editorCommitLine: Double = 0.15
  static let editorCommitRowHover: Double = 0.045
  static let editorCommitLocalRefGround: Double = 0.20
  static let editorCommitRemoteRefGround: Double = 0.08

  /// コミット概要の SHA 札・マージ注記・状態カードの地（いずれも `surfaceInk` の α）。
  static let editorCommitOverviewShaGround: Double = 0.07
  static let editorCommitOverviewMergeNoteGround: Double = 0.05
  static let editorCommitOverviewStateGround: Double = 0.035

  /// 変更タブ下部の未 push コミット行のホバー地（`surfaceInk` の α）。
  static let editorScmUnpushedRowHover: Double = 0.06
}

extension Theme.Color {
  /// コミット概要のマージ注記・状態カードの枠線（`borderInk` の α。light .14・dark .08）。
  static let editorCommitOverviewCardBorder = editorPerAppearance(
    light: borderInk.withAlphaComponent(0.14), dark: borderInk.withAlphaComponent(0.08))
}
