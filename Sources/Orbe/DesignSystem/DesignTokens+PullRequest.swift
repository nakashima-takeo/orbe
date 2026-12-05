import AppKit

extension Theme.Typography {
  /// PR のパネル。切り替え（sans 12.5 medium と数 mono 10.5 medium）・コミットの題（sans 12.5）・コメントの数、コミットの
  /// メタの行、進み具合（mono 10.5）。変更ファイルの列の名前と状態の字は Files のツリーの行と同じ字、ディレクトリはソース管理と
  /// 同じ字を使う。
  static let editorPrTab = NSFont.systemFont(ofSize: 12.5, weight: .medium)
  static let editorPrTabCount = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
  static let editorPrCommitTitle = NSFont.systemFont(ofSize: 12.5, weight: .regular)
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
  static let editorPrFilterButtonRadius: CGFloat = 6
  static let editorPrProgressBar: CGFloat = 3
  /// 変更ファイルの列の、PR にしか無い部品。「概要」の行の下の空き 3（行の高さはツリーの行の高さにこれを足す）、行の印 14・
  /// コメントの数の印 12、確認済みのチェック 14（角丸 4）。ほかの寸法は Files のツリーの行と同じ。
  static let editorPrOverviewRowGap: CGFloat = 3
  static let editorPrRowGlyph: CGFloat = 14
  static let editorPrRowCommentGlyph: CGFloat = 12
  static let editorPrCheckbox: CGFloat = 14
  static let editorPrCheckboxRadius: CGFloat = 4
  /// コミットの列。行の左右の内側 6、コミットの行の高さ 44（2 段）、「古いコミット N 件は表示していません」の行の高さ 24、
  /// 線と点の列の幅 14、コミットの点 8。
  static let editorPrCommitInset: CGFloat = 6
  static let editorPrCommitRow: CGFloat = 44
  static let editorPrCommitNoteRow: CGFloat = 24
  static let editorPrCommitGuide: CGFloat = 14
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
  /// 概要の行の中の間——頭の行とブランチの行の部品の間 8・頭文字の丸と名前の間 6・追加と削除の行数の間 6・状態の札の点と字の
  /// 間 6・ブランチの札の印と名前の間 5・ずれの文の前の空き 6。区分の中の上の空き——題 8・ブランチの行 10・次の行へ送った
  /// ずれの文 8・説明 12。
  static let editorPrOverviewMetaGap: CGFloat = 8
  static let editorPrOverviewAvatarGap: CGFloat = 6
  static let editorPrOverviewLinesGap: CGFloat = 6
  static let editorPrPillDotGap: CGFloat = 6
  static let editorPrOverviewChipGlyphGap: CGFloat = 5
  static let editorPrOverviewDriftLeading: CGFloat = 6
  static let editorPrOverviewTitleTop: CGFloat = 8
  static let editorPrOverviewBranchTop: CGFloat = 10
  static let editorPrOverviewDriftTop: CGFloat = 8
  static let editorPrOverviewDescriptionTop: CGFloat = 12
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
  /// 未解決のスレッドの行の場所の字の、ホバーの下線の基線からの下がり。
  static let editorPrTodoUnderlineOffset: CGFloat = 2
  /// 上のバーの印（PR の札のブランチ名の間の →・「レビュー」のボタンの吹き出し）の大きさと、ボタンの印と数の間。
  static let editorPrBarGlyph: CGFloat = 12
  static let editorPrBarCountGap: CGFloat = 3
}

extension Theme.Color {
  /// 確認済みのチェックの付いていない地（dark は黒の α .16、light は ink の α .03）。
  static let editorPrCheckGround = prDynAB(light: (0x3a3151, 0.03), dark: (0x000000, 0.16))
  /// 概要の状態の表の行の間の線（borderInk の α。light .14・dark .08）。
  static let editorPrStatusLine = editorPerAppearance(
    light: borderInk.withAlphaComponent(0.14), dark: borderInk.withAlphaComponent(0.08))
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
  /// 強調しているスレッドの箱の外側の輪（accent の α .25）と影（黒の α .3）。
  static let editorPrThreadHighlightRing = accentPrimary.withAlphaComponent(0.25)
  static let editorPrThreadHighlightShadow = NSColor.black.withAlphaComponent(0.3)
  /// インラインコードの地（accent の α .12）。
  static let editorPrInlineCode = accentPrimary.withAlphaComponent(0.12)
  /// 入力欄のフォーカスのある枠（accent の α .6）と、その中の選択の地。
  static let editorPrFieldFocus = accentPrimary.withAlphaComponent(0.6)
  static let editorPrFieldSelection = accentPrimary.withAlphaComponent(0.35)
  static let editorPrFieldSelectionInactive = accentPrimary.withAlphaComponent(0.18)
  /// 未送信の札の枠（editorWaitingInk の α .5）。
  static let editorPrPendingBorder = editorWaitingInk.withAlphaComponent(0.5)
  /// スレッドの箱の下端の帯——失敗の帯の地（danger の α .12）と上辺の線（α .32）、競合の帯の地（editorWaitingInk の α .12）と上辺の線
  /// （α .35）。
  static let editorPrFailureBand = danger.withAlphaComponent(0.12)
  static let editorPrFailureBandLine = danger.withAlphaComponent(0.32)
  static let editorPrConflictBand = editorWaitingInk.withAlphaComponent(0.12)
  static let editorPrConflictBandLine = editorWaitingInk.withAlphaComponent(0.35)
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
  /// スレッドの頭・コメントのメタの行・置き場所の文（sans 11.5）、頭の「未送信」と未送信のレビューへの案内（sans 11
  /// medium）、アバターの頭文字（sans 10.5 semibold）、書いた人（sans 11.5 semibold）、本文（sans 12.5）とインラインコード・
  /// コードブロック（mono 11.5）、欄のボタン（sans 11.5。主ボタンは semibold）とその中のキーの札（sans 9.5 semibold）、すぐ
  /// 公開する返信の案内（sans 11）、箱の下端の帯（sans 11.5。行高 1.5）。未送信の札は `editorTag` を使う。
  static let editorPrThreadHead = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorPrThreadPending = NSFont.systemFont(ofSize: 11, weight: .medium)
  static let editorPrThreadAvatar = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
  static let editorPrThreadAuthor = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
  static let editorPrThreadBody = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorPrThreadBodyStrong = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
  static let editorPrThreadCode = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let editorPrThreadButton = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorPrThreadPrimaryButton = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
  static let editorPrThreadKeyCap = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
  static let editorPrThreadHint = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let editorPrThreadBand = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorPrThreadBandLineHeight: CGFloat = 1.5
  /// 本文の行の高さ（倍率）。
  static let editorPrThreadBodyLineHeight: CGFloat = 1.6
  /// 返信欄と新しいコメントの欄の字（sans 12）と、その 1 行の高さ（pt）。
  static let editorPrReplyField = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorPrReplyFieldLine: CGFloat = 18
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
  /// スレッドの箱（外余白 上 6・右 14・下 10・左 0〔左は本文の区画の左端〕・最大幅 680・最小幅 240・角丸 9・枠 1・
  /// 影 0 8 22）と頭（高さ 34・左右の余白 12・間 8）、状態の点 6、コメントの列（上の余白 10・下の余白 8・件の間 18）、
  /// アバター 22 と中身の間 10、メタの行の間 8、メタの行と本文の間 3。
  static let editorPrThreadTop: CGFloat = 6
  static let editorPrThreadRight: CGFloat = 14
  static let editorPrThreadBottom: CGFloat = 10
  static let editorPrThreadMaxWidth: CGFloat = 680
  static let editorPrThreadMinWidth: CGFloat = 240
  static let editorPrThreadRadius: CGFloat = 9
  static let editorPrThreadShadowY: CGFloat = 8
  static let editorPrThreadShadowBlur: CGFloat = 22
  /// 強調しているスレッドの箱——内側の枠 1.5（accent.bright）・外側の輪 3・影 0 10 26。
  static let editorPrThreadHighlightStroke: CGFloat = 1.5
  static let editorPrThreadHighlightRing: CGFloat = 3
  static let editorPrThreadHighlightShadowY: CGFloat = 10
  static let editorPrThreadHighlightShadowBlur: CGFloat = 26
  static let editorPrThreadHead: CGFloat = 34
  static let editorPrThreadPadX: CGFloat = 12
  static let editorPrThreadGap: CGFloat = 8
  static let editorPrThreadDot: CGFloat = 6
  static let editorPrThreadListTop: CGFloat = 10
  static let editorPrThreadListBottom: CGFloat = 8
  static let editorPrThreadCommentGap: CGFloat = 18
  static let editorPrThreadAvatar: CGFloat = 22
  static let editorPrThreadAvatarGap: CGFloat = 10
  static let editorPrThreadMetaGap: CGFloat = 8
  static let editorPrThreadBodyTop: CGFloat = 3
  /// 欄のブロック——余白（上 6・右 10・下 10。左は箱の左右の余白 12）、入力の段と操作の段の間 8、入力欄（上下の余白 5・
  /// 左右の余白 9。角丸とフォーカスの枠の太さは `editorFieldRadius`・`editorFieldFocusStroke`）、ボタン（高さ 24・左右の
  /// 余白 9・角丸 6・間 6）、主ボタンの中のキーの札（高さ 15・最小の幅 15・左右の余白 4・角丸 5・字との間 5）、送信中の
  /// スピナー（10 角・線 1.5・字との間 5）、未送信のレビューへの案内の点と字の間 5。
  static let editorPrComposerTop: CGFloat = 6
  static let editorPrComposerRight: CGFloat = 10
  static let editorPrComposerBottom: CGFloat = 10
  static let editorPrComposerGap: CGFloat = 8
  static let editorPrFieldPadY: CGFloat = 5
  static let editorPrFieldPadX: CGFloat = 9
  static let editorPrButton: CGFloat = 24
  static let editorPrButtonPadX: CGFloat = 9
  static let editorPrButtonRadius: CGFloat = 6
  static let editorPrButtonGap: CGFloat = 6
  static let editorPrKeyCap: CGFloat = 15
  static let editorPrKeyCapPadX: CGFloat = 4
  static let editorPrKeyCapRadius: CGFloat = 5
  static let editorPrKeyCapGap: CGFloat = 5
  static let editorPrSpinner: CGFloat = 10
  static let editorPrSpinnerStroke: CGFloat = 1.5
  static let editorPrSpinnerGap: CGFloat = 5
  static let editorPrHintDotGap: CGFloat = 5
  /// スレッドの箱の下端の帯の余白（上下 8・左右 12）。
  static let editorPrBandPadY: CGFloat = 8
  static let editorPrBandPadX: CGFloat = 12
  /// 本文の段の間・字下げ（箇条書き 16）・引用の線 2 とその後の空き 8・コードブロックの余白 8 と角丸 4・インラインコードの
  /// 左右の余白 5 と角丸 4。
  static let editorPrBodyBlockGap: CGFloat = 6
  static let editorPrBodyListIndent: CGFloat = 16
  /// 番号付きの箇条書きの番号（右揃え）と本文の間。
  static let editorPrBodyListMarkerGap: CGFloat = 6
  static let editorPrBodyQuoteBar: CGFloat = 2
  static let editorPrBodyQuoteGap: CGFloat = 8
  static let editorPrBodyCodePad: CGFloat = 8
  static let editorPrBodyCodeRadius: CGFloat = 4
  static let editorPrInlineCodePad: CGFloat = 5
  static let editorPrInlineCodeRadius: CGFloat = 4
  /// コメントのメタの行に並べる「編集」「削除」（字のボタン → `editorTextButton`）の間 8 と、編集の欄（本文の所の上の空き 4 と
  /// 下の空き 8）。
  static let editorPrCommentButtonGap: CGFloat = 8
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
  /// 欄のブロック——入力欄の地（`surfaceInk` の α。フォーカスがある間は .08）と、副ボタンの地（`surfaceInk` の α。ホバーで
  /// .13）。
  static let editorPrField: Double = 0.065
  static let editorPrFieldFocused: Double = 0.08
  static let editorPrButtonFill: Double = 0.08
  static let editorPrButtonFillHover: Double = 0.13
  /// 概要の状態の表と未解決のスレッドの行の地、レビュアーの札の地（どれも `surfaceInk` の α）。
  static let editorPrStatusGround: Double = 0.045
  static let editorPrReviewerChip: Double = 0.07
  /// 概要の状態の札の地（札の色の α）とブランチの札の地（`EditorStyle.fill` の α）。
  static let editorPrPillGround: Double = 0.17
  static let editorPrBranchChip: Double = 0.07
  /// 提案の段の頭の地（`surfaceInk` の α）と枠（`borderInk` の α）。
  static let editorPrSuggestionHead: Double = 0.045
  static let editorPrSuggestionBorder: Double = 0.15
  /// レビューのポップアップ: 全体へのコメント欄の地（`surfaceInk` の α）と、欄・種類の枠（`surfaceInk` の α）、選んだ種類の
  /// 地と枠（中立は `surfaceInk`、承認は success、変更を依頼は editorWaitingInk の α）、場所の札の地（accent の α）、下端の帯の地と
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

extension Theme.Motion {
  /// 見せるよう頼まれたスレッドを強調しておく時間（秒）。
  static let editorPrThreadHighlight: Double = 2
}
