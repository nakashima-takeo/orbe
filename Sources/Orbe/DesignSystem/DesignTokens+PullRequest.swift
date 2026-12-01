import AppKit

extension Theme.Typography {
  /// PR のパネル。切り替え（sans 12.5 medium と数 mono 10.5 medium）・行の名前とコミットの題（sans 12.5）・フォルダの名前
  /// （mono 11.5）・バッジの字（mono 10.5 semibold）・コメントの数とコミットのメタの行と進み具合（mono 10.5）。ディレクトリは
  /// ソース管理と同じ字を使う。
  static let editorPrTab = NSFont.systemFont(ofSize: 12.5, weight: .medium)
  static let editorPrTabCount = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
  static let editorPrRowName = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorPrFolder = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let editorPrBadge = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
  static let editorPrCount = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let editorPrCommitMeta = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let editorPrProgress = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  /// PR の概要。頭の行とブランチの行（mono 11.5）・状態の札（mono 11 semibold）・追加と削除の行数（mono 11）・題（sans 24
  /// semibold。行の高さ 1.25・字間 −.015em）・頭文字の丸（sans 9 semibold）。説明の本文はコメントの本文と同じ字を使う。
  static let editorPrOverviewMeta = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let editorPrOverviewPill = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
  static let editorPrOverviewLines = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorPrOverviewTitle = NSFont.systemFont(ofSize: 24, weight: .semibold)
  static let editorPrOverviewTitleLineHeight: CGFloat = 1.25
  static let editorPrOverviewTitleTracking: CGFloat = -0.36
  static let editorPrAvatar = NSFont.systemFont(ofSize: 9, weight: .semibold)
  /// 概要の区分の見出し（sans 12.5 semibold）と数（mono 11 medium）と右端の字（sans 11.5）、状態の表の行（sans 12.5）と
  /// 項目名（sans 11.5）・値（sans 12.5 semibold）・強めた字（sans 12.5 medium）・レビュアーの札の状態（sans 11.5）、
  /// 未解決のスレッドの行の本文（sans 13。書いた人は semibold）・場所と時刻（mono 11）・頭文字の丸（sans 11 semibold）。
  static let editorPrSection = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
  static let editorPrSectionCount = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
  static let editorPrSectionNote = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorPrStatusRow = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorPrStatusLabel = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorPrStatusValue = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
  static let editorPrStatusStrong = NSFont.systemFont(ofSize: 12.5, weight: .medium)
  static let editorPrReviewerState = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorPrTodoText = NSFont.systemFont(ofSize: 13, weight: .regular)
  static let editorPrTodoAuthor = NSFont.systemFont(ofSize: 13, weight: .semibold)
  static let editorPrTodoPlace = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorPrTodoAvatar = NSFont.systemFont(ofSize: 11, weight: .semibold)
}

extension Theme.Layout {
  /// PR のパネルの左の列。切り替え（高さ 24・左右 9・角丸 6・間 2）、絞り込みの欄（高さ 26）とボタン（24 角・角丸 6・印 14）、
  /// 進み具合の棒（高さ 3・角丸 2）。
  static let editorPrTab: CGFloat = 24
  static let editorPrTabPadX: CGFloat = 9
  static let editorPrTabRadius: CGFloat = 6
  static let editorPrFilterField: CGFloat = 26
  static let editorPrFilterButton: CGFloat = 24
  static let editorPrProgressBar: CGFloat = 3
  /// 変更ファイルの列とコミットの列の行。行の地の左右の余白 6・角丸 6、行の高さ 24（「概要」の行は下の空き 4 を含めて 28、
  /// コミットの行は 2 段で 44）、行の印 14・コメントの数の印 12、バッジの字の幅 12、確認済みのチェック 14（角丸 4）、字下げの
  /// 線の段の幅 14、コミットの点 8。
  static let editorPrRowInset: CGFloat = 6
  static let editorPrRowRadius: CGFloat = 6
  static let editorPrRow: CGFloat = 24
  static let editorPrOverviewRow: CGFloat = 28
  static let editorPrCommitRow: CGFloat = 44
  static let editorPrRowGlyph: CGFloat = 14
  static let editorPrRowCommentGlyph: CGFloat = 12
  static let editorPrBadge: CGFloat = 12
  static let editorPrCheckbox: CGFloat = 14
  static let editorPrCheckboxRadius: CGFloat = 4
  static let editorPrGuide: CGFloat = 14
  static let editorPrCommitDot: CGFloat = 8
  /// PR の概要。余白（上 20・右 24・下 16・左 22）と最大幅 940、状態の札（高さ 20・左右 9・点 6）、頭文字の丸 16、ブランチの札
  /// （高さ 22・左右 8・角丸 6・印 12）。
  static let editorPrOverviewTop: CGFloat = 20
  static let editorPrOverviewTrailing: CGFloat = 24
  static let editorPrOverviewBottom: CGFloat = 16
  static let editorPrOverviewLeading: CGFloat = 22
  static let editorPrOverviewMaxWidth: CGFloat = 940
  static let editorPrPill: CGFloat = 20
  static let editorPrPillPadX: CGFloat = 9
  static let editorPrPillDot: CGFloat = 6
  static let editorPrAvatar: CGFloat = 16
  static let editorPrBranchChip: CGFloat = 22
  static let editorPrBranchChipPadX: CGFloat = 8
  static let editorPrBranchChipRadius: CGFloat = 6
  static let editorPrOverviewGlyph: CGFloat = 12
  /// 概要の区分の見出し（上 16・最小の高さ 24・間 8）、状態の表（上 8・角丸 10・行の最小の高さ 40・間 12・左 14 右 10・
  /// 項目名の幅 64・値の幅 152 と印との間 7・印 13・詳細の間 8）、レビュアーの札（高さ 22・左 3 右 10・間 6）、チェックの一覧の
  /// 行（高さ 32）、未解決のスレッドの一覧（上 8・行の間 4）と行（最小の高さ 48・上下 6・左右 10・角丸 10・間 8・頭文字の丸 26・
  /// 本文の左 4 右 6・2 行目の上 1・書いた人の後 8・1 行目の高さ 18・2 行目の高さ 16）。
  static let editorPrSectionTop: CGFloat = 16
  static let editorPrSection: CGFloat = 24
  static let editorPrSectionGap: CGFloat = 8
  static let editorPrStatusTop: CGFloat = 8
  static let editorPrStatusRadius: CGFloat = 10
  static let editorPrStatusRow: CGFloat = 40
  static let editorPrStatusGap: CGFloat = 12
  static let editorPrStatusPadLeading: CGFloat = 14
  static let editorPrStatusPadTrailing: CGFloat = 10
  static let editorPrStatusLabel: CGFloat = 64
  static let editorPrStatusValue: CGFloat = 152
  static let editorPrStatusValueGap: CGFloat = 7
  static let editorPrStatusGlyph: CGFloat = 13
  static let editorPrStatusDetailGap: CGFloat = 8
  static let editorPrReviewerChip: CGFloat = 22
  static let editorPrReviewerChipPadLeading: CGFloat = 3
  static let editorPrReviewerChipPadTrailing: CGFloat = 10
  static let editorPrReviewerChipGap: CGFloat = 6
  static let editorPrCheckRow: CGFloat = 32
  static let editorPrTodoTop: CGFloat = 8
  static let editorPrTodoGap: CGFloat = 4
  static let editorPrTodoRow: CGFloat = 48
  static let editorPrTodoPadY: CGFloat = 6
  static let editorPrTodoPadX: CGFloat = 10
  static let editorPrTodoRadius: CGFloat = 10
  static let editorPrTodoRowGap: CGFloat = 8
  static let editorPrTodoAvatar: CGFloat = 26
  static let editorPrTodoBodyLeading: CGFloat = 4
  static let editorPrTodoBodyTrailing: CGFloat = 6
  static let editorPrTodoLineGap: CGFloat = 1
  static let editorPrTodoAuthorGap: CGFloat = 8
  static let editorPrTodoTextLine: CGFloat = 18
  static let editorPrTodoPlaceLine: CGFloat = 16
  /// 上のバーの印（PR の札のブランチ名の間の →・「レビュー」のボタンの吹き出し）の大きさと、ボタンの印と数の間。
  static let editorPrBarGlyph: CGFloat = 12
  static let editorPrBarCountGap: CGFloat = 3
}

extension Theme.Color {
  /// 確認済みのチェックの付いていない地（dark は黒の α .16、light は ink の α .03）と、コミットの点の中の地（左の列の地）。
  static let editorPrCheckGround = prDynAB(light: (0x3a3151, 0.03), dark: (0x000000, 0.16))
  static let editorPrCommitDotGround = prDynAB(light: (0xf3f1f8, 1), dark: (0x14121a, 1))
  /// 概要の状態の表の行の間の線。
  static let editorPrStatusLine = prDynAB(light: (0x6e5aaa, 0.14), dark: (0xffdcb4, 0.08))
}

/// PR のコメント（スレッド・行の頭のコメントの印）とレビューのポップアップ。半透明の面はエディター共通の換算
/// （`EditorStyle.sunk` / `fill` / `hairline`）に揃える。
extension Theme.Color {
  /// スレッドのある diff の行の地（accent の α .14）と、書いている範囲の行の地（accent の α .22）。
  static let editorPrThreadRow = accentPrimary.withAlphaComponent(0.14)
  static let editorPrDraftRow = accentPrimary.withAlphaComponent(0.22)
  /// コメントできる diff の行の頭の線（accent の α .55）。
  static let editorPrMarkLine = accentPrimary.withAlphaComponent(0.55)
  /// スレッドの箱の地（パネル地の α .85。ブラーなしの半透明塗り）・枠（accent の α .35）・影（影色の α .35）。
  static let editorPrThreadGround = prDynAB(light: (0xffffff, 0.85), dark: (0x1e1a26, 0.85))
  static let editorPrThreadBorder = accentPrimary.withAlphaComponent(0.35)
  static let editorPrThreadShadow = prDynAB(light: (0x5a4696, 0.35), dark: (0x000000, 0.35))
  /// スレッドの頭の帯（accent の α .08）。
  static let editorPrThreadHead = accentPrimary.withAlphaComponent(0.08)
  /// インラインコードの地（accent の α .12）。
  static let editorPrInlineCode = accentPrimary.withAlphaComponent(0.12)
  /// 返信欄の焦点のある枠（accent の α .55）と、その中の選択の地。
  static let editorPrFieldFocus = accentPrimary.withAlphaComponent(0.55)
  static let editorPrFieldSelection = accentPrimary.withAlphaComponent(0.35)
  static let editorPrFieldSelectionInactive = accentPrimary.withAlphaComponent(0.18)
  /// 未送信の札の枠（editorCaution の α .4）。
  static let editorPrPendingBorder = editorCaution.withAlphaComponent(0.4)
  /// 提案の段の行の地（追加の色の α .05）。
  static let editorPrSuggestionRow = diffAdded.withAlphaComponent(0.05)

  /// `DesignTokens.swift` の private ヘルパは参照不可なので自前で持つ。外観ごとに色と α が違う色。
  private static func prDynAB(light: (Int, CGFloat), dark: (Int, CGFloat)) -> NSColor {
    NSColor(name: nil) { ap in
      let (hex, alpha) = ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
        blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }
  }
}

extension Theme.Typography {
  /// スレッドの頭・コメントのメタの行・返信の行の下の失敗の文（sans 11）、頭の状態（mono 10.5）、アバターの頭文字（sans 10
  /// semibold）、書いた人（sans 11 semibold）、未送信の札（sans 10）、本文（sans 12）とインラインコード・コードブロック（mono 12）、
  /// 返信の行のボタン（sans 11.5。「レビューに追加」は semibold）。
  static let editorPrThreadHead = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let editorPrThreadStatus = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let editorPrThreadAvatar = NSFont.systemFont(ofSize: 10, weight: .semibold)
  static let editorPrThreadAuthor = NSFont.systemFont(ofSize: 11, weight: .semibold)
  static let editorPrThreadBadge = NSFont.systemFont(ofSize: 10, weight: .regular)
  static let editorPrThreadBody = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorPrThreadBodyStrong = NSFont.systemFont(ofSize: 12, weight: .semibold)
  static let editorPrThreadCode = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  static let editorPrThreadButton = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorPrThreadPrimaryButton = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
  /// 本文の行の高さ（倍率）。
  static let editorPrThreadBodyLineHeight: CGFloat = 1.6
  /// 返信欄の字（sans 12）と、その 1 行の高さ（pt）。
  static let editorPrReplyField = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorPrReplyFieldLine: CGFloat = 16
  /// 編集の欄の字（sans 12.5）と、その 1 行の高さ（pt。行高 1.6）。
  static let editorPrEditField = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorPrEditFieldLine: CGFloat = 20
  /// 提案の段の頭（mono 10.5）。行の字は本文のコードブロックと、行番号はエディターの行番号と同じ字を使う。
  static let editorPrSuggestionHead = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  /// レビューのポップアップ: 区分の見出し（sans 10.5 semibold）、全体へのコメント欄（sans 12.5。
  /// 1 行の高さ 20）、未送信のコメントの行（sans 12）とその場所の札（mono 11.5）、種類（sans 12。選んだ種類は semibold）。
  static let editorPrPopupHeading = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
  static let editorPrPopupField = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorPrPopupFieldLine: CGFloat = 20
  static let editorPrPopupRow = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorPrPopupRef = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let editorPrPopupEvent = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorPrPopupEventSelected = NSFont.systemFont(ofSize: 12, weight: .semibold)
}

extension Theme.Layout {
  /// スレッドの箱（外余白 上 4・右 16・下 8・左 0〔左は本文の区画の左端〕・角丸 6・枠 1・影 0 10 30）と頭
  /// （高さ 26・左右の余白 12・間 8）、状態の点 6、コメントの列（余白 10 12・件の間 12）、アバター 20 と中身の間 10、
  /// メタの行の間 6、返信の行（高さ 26・下の余白 10・間 8）、ボタンの左右の余白 10、返信欄の左右の余白 8。
  static let editorPrThreadTop: CGFloat = 4
  static let editorPrThreadRight: CGFloat = 16
  static let editorPrThreadBottom: CGFloat = 8
  static let editorPrThreadRadius: CGFloat = 6
  static let editorPrThreadShadowY: CGFloat = 10
  static let editorPrThreadShadowBlur: CGFloat = 30
  static let editorPrThreadHead: CGFloat = 26
  static let editorPrThreadPadX: CGFloat = 12
  static let editorPrThreadGap: CGFloat = 8
  static let editorPrThreadDot: CGFloat = 6
  static let editorPrThreadListPadY: CGFloat = 10
  static let editorPrThreadCommentGap: CGFloat = 12
  static let editorPrThreadAvatar: CGFloat = 20
  static let editorPrThreadAvatarGap: CGFloat = 10
  static let editorPrThreadMetaGap: CGFloat = 6
  static let editorPrThreadControl: CGFloat = 26
  static let editorPrThreadButtonPadX: CGFloat = 10
  static let editorPrThreadFieldPadX: CGFloat = 8
  /// 本文の段の間・字下げ（箇条書き 16）・引用の線 2 とその後の空き 8・コードブロックの余白 8 と角丸 4・インラインコードの
  /// 左右の余白 4 と角丸 3。
  static let editorPrBodyBlockGap: CGFloat = 6
  static let editorPrBodyListIndent: CGFloat = 16
  /// 番号付きの箇条書きの番号（右揃え）と本文の間。
  static let editorPrBodyListMarkerGap: CGFloat = 6
  static let editorPrBodyQuoteBar: CGFloat = 2
  static let editorPrBodyQuoteGap: CGFloat = 8
  static let editorPrBodyCodePad: CGFloat = 8
  static let editorPrBodyCodeRadius: CGFloat = 4
  static let editorPrInlineCodePad: CGFloat = 4
  static let editorPrInlineCodeRadius: CGFloat = 3
  /// コメントのメタの行に並べる「編集」「削除」（字のボタン → `editorTextButton`）の間 2 と、編集の欄（入力欄の上下の
  /// 余白 4・本文の所の上の空き 4 と下の空き 8）。
  static let editorPrCommentButtonGap: CGFloat = 2
  static let editorPrEditFieldPadY: CGFloat = 4
  static let editorPrEditTop: CGFloat = 4
  static let editorPrEditBottom: CGFloat = 8
  /// 提案の段——枠の角丸 8、頭（高さ 24・左右の余白 10）、行の高さ 18、行番号の列（幅 40・右の余白 8）、＋ の列（幅 20）。
  static let editorPrSuggestionRadius: CGFloat = 8
  static let editorPrSuggestionHead: CGFloat = 24
  static let editorPrSuggestionHeadPadX: CGFloat = 10
  static let editorPrSuggestionLine: CGFloat = 18
  static let editorPrSuggestionNumber: CGFloat = 40
  static let editorPrSuggestionNumberPad: CGFloat = 8
  static let editorPrSuggestionSign: CGFloat = 20
  /// 行の頭のコメントの印——頭の列の幅 24・線の幅 3・＋ の地 16×16 と角丸 4・中の ＋ の長さ 10 と線の幅 1.5。
  static let editorPrMarkColumn: CGFloat = 24
  static let editorPrMarkLineWidth: CGFloat = 3
  static let editorPrMarkButton: CGFloat = 16
  static let editorPrMarkButtonRadius: CGFloat = 4
  static let editorPrMarkPlus: CGFloat = 10
  static let editorPrMarkPlusStroke: CGFloat = 1.5
  /// レビューのポップアップ: 区分（余白 12 12 0・段の間 6・見出しの左右 2）、全体へのコメント欄（1 行のときの高さ 30——行の
  /// 高さ 20 と上下 5）とその箱（余白 5 12——欄の上下 5 と合わせて 10・角丸 9）、
  /// 未送信のコメントの行（高さ 26・間 10・左右の余白 8・角丸 6・見せる行の数 6）とその場所の札（左右の余白 6・角丸 4）、
  /// 下端（余白 12・上の空き 12・間 10）、種類（高さ 30・左 9 右 11・角丸 8・間 6・印 13）、下端の帯（余白 9 14 10）。
  static let editorPrPopupPad: CGFloat = 12
  static let editorPrPopupSectionGap: CGFloat = 6
  static let editorPrPopupHeadingPadX: CGFloat = 2
  static let editorPrPopupFieldPadX: CGFloat = 12
  static let editorPrPopupFieldPadY: CGFloat = 5
  static let editorPrPopupFieldHeight: CGFloat = 30
  static let editorPrPopupFieldRadius: CGFloat = 9
  static let editorPrPopupRow: CGFloat = 26
  static let editorPrPopupRowGap: CGFloat = 10
  static let editorPrPopupRowPadX: CGFloat = 8
  static let editorPrPopupRowRadius: CGFloat = 6
  static let editorPrPopupRows = 6
  static let editorPrPopupRefPadX: CGFloat = 6
  static let editorPrPopupRefRadius: CGFloat = 4
  static let editorPrPopupFooterGap: CGFloat = 10
  static let editorPrPopupEvent: CGFloat = 30
  static let editorPrPopupEventPadLeading: CGFloat = 9
  static let editorPrPopupEventPadTrailing: CGFloat = 11
  static let editorPrPopupEventRadius: CGFloat = 8
  static let editorPrPopupEventGap: CGFloat = 6
  static let editorPrPopupEventGlyph: CGFloat = 13
  static let editorPrPopupBandPadX: CGFloat = 14
  static let editorPrPopupBandPadTop: CGFloat = 9
  static let editorPrPopupBandPadBottom: CGFloat = 10
}

extension Theme.Opacity {
  /// 概要の状態の表と未解決のスレッドの行の地、レビュアーの札の地（どれも `surfaceInk` の α）。
  static let editorPrStatusGround: Double = 0.045
  static let editorPrReviewerChip: Double = 0.07
  /// 提案の段の頭の地（`surfaceInk` の α）と枠（`borderInk` の α）。
  static let editorPrSuggestionHead: Double = 0.045
  static let editorPrSuggestionBorder: Double = 0.15
  /// レビューのポップアップ: 全体へのコメント欄の地（`surfaceInk` の α）と、欄・種類の枠（`surfaceInk` の α）、選んだ種類の
  /// 地と枠（中立は `surfaceInk`、承認は success、変更を依頼は stateWaiting の α）、場所の札の地（accent の α）、下端の帯の地と
  /// 上の線（帯の色の α）。
  static let editorPrPopupField: Double = 0.05
  static let editorPrPopupLine: Double = 0.15
  static let editorPrPopupEventOn: Double = 0.1
  static let editorPrPopupEventOnBorder: Double = 0.3
  static let editorPrPopupApproveOn: Double = 0.16
  static let editorPrPopupApproveOnBorder: Double = 0.65
  static let editorPrPopupChangesOn: Double = 0.14
  static let editorPrPopupChangesOnBorder: Double = 0.6
  static let editorPrPopupRef: Double = 0.2
  static let editorPrPopupBand: Double = 0.1
  static let editorPrPopupBandLine: Double = 0.3
}
