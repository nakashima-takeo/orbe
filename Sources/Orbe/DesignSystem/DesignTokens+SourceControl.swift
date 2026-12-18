import AppKit

extension Theme.Typography {
  /// ソース管理。区分の見出しの名前（sans 11 semibold）と件数のバッジ（mono 10 semibold）・ファイルの行の名前（sans 12）と
  /// ディレクトリ（mono 11）と状態の字（mono 10.5 semibold）・注記の行（sans 11）・区分の一覧の帯の名前（sans 11.5 semibold）と
  /// ファイル数（mono 11）。`editorScmDirectory`（sans 11）は PR のパネルの行の控えめな字。
  static let editorScmSection = NSFont.systemFont(ofSize: 11, weight: .semibold)
  static let editorScmCount = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
  static let editorScmFile = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorScmDirectory = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let editorScmPath = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorScmBadge = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
  static let editorScmNote = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let editorScmBand = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
  static let editorScmBandCount = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  /// 変更タブ下部の未 push コミット——見出し（mono 10・字間 0.06em）・題（sans 12）・短縮 SHA（mono 10.5）。
  static let editorScmUnpushedHeading = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
  static let editorScmUnpushedHeadingTracking: CGFloat = 0.6
  static let editorScmUnpushedTitle = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorScmUnpushedSha = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
}

extension Theme.Layout {
  /// ソース管理。タブの行のツール（再読込と「…」）の角と印とその間。
  static let editorScmGlyph: CGFloat = 13
  static let editorScmTool: CGFloat = 20
  static let editorScmToolGap: CGFloat = 1
  /// 変更の列の行の左右の余白、「すべての変更」の行の下の間隔と印の寸法。
  static let editorScmListInset: CGFloat = 6
  static let editorScmAllGap: CGFloat = 3
  static let editorScmAllGlyph: CGFloat = 14
  /// 区分の見出し。高さ 22、下の間隔 1、「変更」の見出しの上の間隔 7、左右の余白（左 8・右 4）、件数のバッジ（最小幅 17・
  /// 高さ 15・左右 5）、名前とバッジの間 6、一括操作のボタン（21×20・印 15・角丸 4・間 2）。
  static let editorScmSectionHead: CGFloat = 22
  static let editorScmSectionGap: CGFloat = 1
  static let editorScmSectionSpace: CGFloat = 7
  static let editorScmSectionLeading: CGFloat = 8
  static let editorScmSectionTrailing: CGFloat = 4
  static let editorScmCountMin: CGFloat = 17
  static let editorScmCountHeight: CGFloat = 15
  static let editorScmCountPadX: CGFloat = 5
  static let editorScmSectionNameGap: CGFloat = 6
  static let editorScmBulkWidth: CGFloat = 21
  static let editorScmBulkHeight: CGFloat = 20
  static let editorScmBulkGlyph: CGFloat = 15
  /// ファイルの行。左右の余白 8、アイコンと名前・名前とディレクトリの間 6、操作のボタン（20 角・印 14・角丸 4・間 2）、
  /// ボタンと状態の字の間 4、状態の字の列の幅 12。
  static let editorScmFilePadX: CGFloat = 8
  static let editorScmFileGap: CGFloat = 6
  static let editorScmRowButton: CGFloat = 20
  static let editorScmRowGlyph: CGFloat = 14
  static let editorScmRowButtonGap: CGFloat = 2
  static let editorScmBadgeGap: CGFloat = 4
  static let editorScmBadge: CGFloat = 12
  /// 注記の行。高さ 25（上 5・字・下 7）・左 14。
  static let editorScmNote: CGFloat = 25
  static let editorScmNoteTop: CGFloat = 5
  static let editorScmNoteLeading: CGFloat = 14
  /// 区分の一覧の先頭の帯。高さ 30（下端の罫線を含む）、左 14・右 12、部品の間 8、字のボタンの印 12（空の一文は、差分を
  /// 表示できない理由の一文と同じ字と余白）。
  static let editorScmBand: CGFloat = 30
  static let editorScmBandLeading: CGFloat = 14
  static let editorScmBandTrailing: CGFloat = 12
  static let editorScmBandGap: CGFloat = 8
  static let editorScmBandGlyph: CGFloat = 12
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
  /// 変更タブ下部の未 push コミット行のホバー地（`surfaceInk` の α）。
  static let editorScmUnpushedRowHover: Double = 0.06
}
