import AppKit

/// diff の本体（並列とインラインの面）と、畳んだ未変更行の帯（`DiffFoldBand`）と、表示できない理由の一文（`DiffNoticeZone`）の
/// トークン。色は `Theme.Color.editorDiff…`。
extension Theme.Typography {
  /// diff の畳んだ未変更行の帯の字（sans 11.5）。
  static let editorDiffFold = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  /// diff を表示できない理由の一文（sans 12）と、その行の高さ（字の大きさの倍率）。
  static let editorDiffNotice = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorDiffNoticeLineHeight: CGFloat = 1.5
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
}

extension Theme.Opacity {
  /// diff の追加・削除の行の地の不透明度（構文色が地の上で読める濃さ）。
  static let editorDiffRow: CGFloat = 0.12
  /// 並列の diff の、左右を揃えるための空きの斜線の不透明度と、並列の 2 面の境（hairline の α）。
  static let editorDiffHatch: CGFloat = 0.3
  static let editorDiffDivider: Double = 0.07
}
