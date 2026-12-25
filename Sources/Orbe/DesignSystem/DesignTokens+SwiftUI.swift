import SwiftUI

/// SwiftUI 向けトークンの窓口。値の正（SSOT）は `Theme`（NSColor/NSFont）。
/// - AppKit: `Theme.Color.x` / `Theme.Typography.x`
/// - SwiftUI: `Color.theme.x` / `Font.theme.x`
/// 余白・角丸・線は CGFloat なので `Theme.Space.bar` 等をそのまま使う。
extension Color {
  static let theme = ThemeColors()
}

/// `Theme.Color`(NSColor) を SwiftUI `Color` に橋渡ししたミラー。動的（dark/light）は維持される。
struct ThemeColors {
  // 背景・面
  let bgBase = Color(nsColor: Theme.Color.bgBase)
  let bgSunken = Color(nsColor: Theme.Color.bgSunken)
  let bgDeepest = Color(nsColor: Theme.Color.bgDeepest)
  let surface0 = Color(nsColor: Theme.Color.surface0)
  let surface1 = Color(nsColor: Theme.Color.surface1)
  let surface2 = Color(nsColor: Theme.Color.surface2)
  let createDashBorder = Color(nsColor: Theme.Color.createDashBorder)
  // テキスト階層
  let textPrimary = Color(nsColor: Theme.Color.textPrimary)
  let textSecondary = Color(nsColor: Theme.Color.textSecondary)
  let textTertiary = Color(nsColor: Theme.Color.textTertiary)
  let textMuted = Color(nsColor: Theme.Color.textMuted)
  let textMutedInactive = Color(nsColor: Theme.Color.textMutedInactive)
  // アクセント
  let accentPrimary = Color(nsColor: Theme.Color.accentPrimary)
  let accentFocus = Color(nsColor: Theme.Color.accentFocus)
  let accentBright = Color(nsColor: Theme.Color.accentBright)
  let onAccent = Color(nsColor: Theme.Color.onAccent)
  // ブランドグリフ ◐ の紫グラデ（テーマ非依存・objectBoundingBox start (0,0) → end (0.6,1)）
  let glyphGradient = LinearGradient(
    colors: [
      Color(red: 0xb1 / 255, green: 0x8a / 255, blue: 0xff / 255),
      Color(red: 0x5b / 255, green: 0x34 / 255, blue: 0xc4 / 255),
    ],
    startPoint: UnitPoint(x: 0, y: 0), endPoint: UnitPoint(x: 0.6, y: 1))
  // 成功・エラー・競合
  let success = Color(nsColor: Theme.Color.success)
  let danger = Color(nsColor: Theme.Color.danger)
  let conflict = Color(nsColor: Theme.Color.conflict)
  // エージェント状態（色は補強。一次情報はグリフ形＋動き）
  let stateWorking = Color(nsColor: Theme.Color.stateWorking)
  let stateWaiting = Color(nsColor: Theme.Color.stateWaiting)
  let stateDone = Color(nsColor: Theme.Color.stateDone)
  let stateIdle = Color(nsColor: Theme.Color.stateIdle)
  let stateDormant = Color(nsColor: Theme.Color.stateDormant)
  // 反転面（選択タブ）上の状態色＝対テーマの状態色
  let stateWorkingInverse = Color(nsColor: Theme.Color.stateWorkingInverse)
  let stateWaitingInverse = Color(nsColor: Theme.Color.stateWaitingInverse)
  let stateDoneInverse = Color(nsColor: Theme.Color.stateDoneInverse)
  // ステータスストリップ・done グリフ
  let statusText = Color(nsColor: Theme.Color.statusText)
  let checkStroke = Color(nsColor: Theme.Color.checkStroke)
  let accentCheckStroke = Color(nsColor: Theme.Color.accentCheckStroke)
  // ヘルプのキーボード可視化（使用キー / 未使用キーの文字色）
  let kbKeyText = Color(nsColor: Theme.Color.kbKeyText)
  let kbKeyMutedText = Color(nsColor: Theme.Color.kbKeyMutedText)
  // セグメント形タブバー
  let tabRowBg = Color(nsColor: Theme.Color.tabRowBg)
  let tabSegBg = Color(nsColor: Theme.Color.tabSegBg)
  let tabActiveText = Color(nsColor: Theme.Color.tabActiveText)
  let tabActiveBgInactive = Color(nsColor: Theme.Color.tabActiveBgInactive)
  let worktreeBar = Theme.Color.worktreeBar.map { Color(nsColor: $0) }
  let tabGroupBg = Color(nsColor: Theme.Color.tabGroupBg)
  let worktreeTint = Theme.Color.worktreeTint.map { Color(nsColor: $0) }
  let worktreeFrame = Theme.Color.worktreeFrame.map { Color(nsColor: $0) }
  let tabDivider = Color(nsColor: Theme.Color.tabDivider)
  // 状態の塗り（事前 alpha 済み）
  let selectionFill = Color(nsColor: Theme.Color.selectionFill)
  let hoverFill = Color(nsColor: Theme.Color.hoverFill)
  let smallPillFill = Color(nsColor: Theme.Color.smallPillFill)
  let plainPillFill = Color(nsColor: Theme.Color.plainPillFill)
  let railFill = Color(nsColor: Theme.Color.railFill)
  // 状態別 tint
  let tintWorking = Color(nsColor: Theme.Color.tintWorking)
  let tintWaiting = Color(nsColor: Theme.Color.tintWaiting)
  let tintDone = Color(nsColor: Theme.Color.tintDone)
  let tintSuccess = Color(nsColor: Theme.Color.tintSuccess)
  let tintRed = Color(nsColor: Theme.Color.tintRed)
  let tintConflict = Color(nsColor: Theme.Color.tintConflict)
  let conflictBorder = Color(nsColor: Theme.Color.conflictBorder)
  // オーバーレイ暗幕
  let scrim = Color(nsColor: Theme.Color.scrim)
  let scrimStrong = Color(nsColor: Theme.Color.scrimStrong)
  // 基色 ink はフルアルファ。view 側で .opacity(α) を掛けて実際の面色にする
  let surfaceInk = Color(nsColor: Theme.Color.surfaceInk)
  let borderInk = Color(nsColor: Theme.Color.borderInk)
  let sunkInk = Color(nsColor: Theme.Color.sunkInk)
  let inputWash = Color(nsColor: Theme.Color.inputWash)
  let inputBorder = Color(nsColor: Theme.Color.inputBorder)
  let tintAccent = Color(nsColor: Theme.Color.tintAccent)
  // 最前面固定中の窓の縁
  let windowPinBorder = Color(nsColor: Theme.Color.windowPinBorder)
  let windowPinBorderInactive = Color(nsColor: Theme.Color.windowPinBorderInactive)
  let windowPinFlashBorder = Color(nsColor: Theme.Color.windowPinFlashBorder)
  // エディター面（空状態）
  let editorGhost = Color(nsColor: Theme.Color.editorGhost)
  let editorListSelection = Color(nsColor: Theme.Color.editorListSelection)
  let editorSidebarGround = Color(nsColor: Theme.Color.editorSidebarGround)
  let editorText = Color(nsColor: Theme.Color.editorText)
  let editorTertiary = Color(nsColor: Theme.Color.editorTertiary)
  let editorMuted = Color(nsColor: Theme.Color.editorMuted)
  let editorWaiting = Color(nsColor: Theme.Color.editorWaiting)
  let editorWaitingInk = Color(nsColor: Theme.Color.editorWaitingInk)
  let editorCaution = Color(nsColor: Theme.Color.editorCaution)
  let editorOnDanger = Color(nsColor: Theme.Color.editorOnDanger)
  let editorBarGroove = Color(nsColor: Theme.Color.editorBarGroove)
  let editorBarInset = Color(nsColor: Theme.Color.editorBarInset)
  let editorConfirmVeil = Color(nsColor: Theme.Color.editorConfirmVeil)
  // git の変化の種類（エクスプローラーのバッジと名前・コミットのボタンのステージ済みの行数）
  let diffAdded = Color(nsColor: Theme.Color.diffAdded)
  let diffRemoved = Color(nsColor: Theme.Color.diffRemoved)
  let diffModified = Color(nsColor: Theme.Color.diffModified)
  // 差分の行選択バナー
  let editorDiffSelectionBannerGround = Color(nsColor: Theme.Color.editorDiffSelectionBannerGround)
  let editorDiffSelectionBannerLine = Color(nsColor: Theme.Color.editorDiffSelectionBannerLine)
}

extension Font {
  static let theme = ThemeFonts()
}

/// `Theme.Typography`(NSFont) を SwiftUI `Font` に橋渡ししたミラー。
struct ThemeFonts {
  let title = Font(Theme.Typography.title as CTFont)
  let label = Font(Theme.Typography.label as CTFont)
  let labelStrong = Font(Theme.Typography.labelStrong as CTFont)
  let body = Font(Theme.Typography.body as CTFont)
  let code = Font(Theme.Typography.code as CTFont)
  let chrome = Font(Theme.Typography.chrome as CTFont)
  let workspaceName = Font(Theme.Typography.workspaceName as CTFont)
  let codeSmall = Font(Theme.Typography.codeSmall as CTFont)
  let codeCompact = Font(Theme.Typography.codeCompact as CTFont)
  let bodySmall = Font(Theme.Typography.bodySmall as CTFont)
  let caption = Font(Theme.Typography.caption as CTFont)
  let captionDigit = Font(Theme.Typography.captionDigit as CTFont)
  let meta = Font(Theme.Typography.meta as CTFont)
  let sectionLabel = Font(Theme.Typography.sectionLabel as CTFont)
  let display = Font(Theme.Typography.display as CTFont)
  // 情報密度優先の行タイポ（worktree パレットの clean）
  let paneRow = Font(Theme.Typography.paneRow as CTFont)
  let paneSegment = Font(Theme.Typography.paneSegment as CTFont)
  // Help（⌘H チートシート）
  let helpTitle = Font(Theme.Typography.helpTitle as CTFont)
  let helpRow = Font(Theme.Typography.helpRow as CTFont)
  let helpSidebarItem = Font(Theme.Typography.helpSidebarItem as CTFont)
  let helpKeyList = Font(Theme.Typography.helpKeyList as CTFont)
  let helpCount = Font(Theme.Typography.helpCount as CTFont)
  let helpSection = Font(Theme.Typography.helpSection as CTFont)
  let helpCaption = Font(Theme.Typography.helpCaption as CTFont)
  let helpKeyFn = Font(Theme.Typography.helpKeyFn as CTFont)
  let helpKeyArrow = Font(Theme.Typography.helpKeyArrow as CTFont)
  // エディター面の空状態
  let editorEmptyTitle = Font(Theme.Typography.editorEmptyTitle as CTFont)
  let editorEmptyText = Font(Theme.Typography.editorEmptyText as CTFont)
  let editorEmptyButton = Font(Theme.Typography.editorEmptyButton as CTFont)
  let editorSidebarNote = Font(Theme.Typography.editorSidebarNote as CTFont)
  // エディター面の骨
  let editorBarSwitch = Font(Theme.Typography.editorBarSwitch as CTFont)
  let editorBarCount = Font(Theme.Typography.editorBarCount as CTFont)
  let editorBarHint = Font(Theme.Typography.editorBarHint as CTFont)
  let editorBarChip = Font(Theme.Typography.editorBarChip as CTFont)
  let editorBarChipFilled = Font(Theme.Typography.editorBarChipFilled as CTFont)
  let editorBarAction = Font(Theme.Typography.editorBarAction as CTFont)
  let editorBarFind = Font(Theme.Typography.editorBarFind as CTFont)
  let editorBarFindCount = Font(Theme.Typography.editorBarFindCount as CTFont)
  let editorDockCard = Font(Theme.Typography.editorDockCard as CTFont)
  let editorRunningProgress = Font(Theme.Typography.editorRunningProgress as CTFont)
  let editorSyncCount = Font(Theme.Typography.editorSyncCount as CTFont)
  let editorCommitPrompt = Font(Theme.Typography.editorCommitPrompt as CTFont)
  let editorKeyCap = Font(Theme.Typography.editorKeyCap as CTFont)
  let editorTextButton = Font(Theme.Typography.editorTextButton as CTFont)
  let editorDiffHeaderPath = Font(Theme.Typography.editorDiffHeaderPath as CTFont)
  let editorDiffHeaderName = Font(Theme.Typography.editorDiffHeaderName as CTFont)
  let editorDiffHeaderBadge = Font(Theme.Typography.editorDiffHeaderBadge as CTFont)
  let editorDiffHeaderLines = Font(Theme.Typography.editorDiffHeaderLines as CTFont)
  let editorDiffSelectionBanner = Font(Theme.Typography.editorDiffSelectionBanner as CTFont)
  let editorDiffSelectionBannerPrimary = Font(
    Theme.Typography.editorDiffSelectionBannerPrimary as CTFont)
  let editorItemButtonPath = Font(Theme.Typography.editorItemButtonPath as CTFont)
  let editorItemButtonName = Font(Theme.Typography.editorItemButtonName as CTFont)
  let editorTag = Font(Theme.Typography.editorTag as CTFont)
  let editorItemListHint = Font(Theme.Typography.editorItemListHint as CTFont)
  let editorTreeRow = Font(Theme.Typography.editorTreeRow as CTFont)
  let editorTreeFolder = Font(Theme.Typography.editorTreeFolder as CTFont)
  let editorTreeBadge = Font(Theme.Typography.editorTreeBadge as CTFont)
  let editorTreeFilter = Font(Theme.Typography.editorTreeFilter as CTFont)
  let editorSearchTitle = Font(Theme.Typography.editorSearchTitle as CTFont)
  let editorSearchField = Font(Theme.Typography.editorSearchField as CTFont)
  let editorSearchOption = Font(Theme.Typography.editorSearchOption as CTFont)
  let editorSearchNote = Font(Theme.Typography.editorSearchNote as CTFont)
  // エディター面の左の列のタブ
  let editorSidebarTab = Font(Theme.Typography.editorSidebarTab as CTFont)
  let editorSidebarTabCount = Font(Theme.Typography.editorSidebarTabCount as CTFont)
  // エディター面の PR のパネル
  let editorPrProgress = Font(Theme.Typography.editorPrProgress as CTFont)
  // エディター面の変更タブ下部の未 push コミット
  let editorScmUnpushedHeading = Font(Theme.Typography.editorScmUnpushedHeading as CTFont)
  let editorScmUnpushedTitle = Font(Theme.Typography.editorScmUnpushedTitle as CTFont)
  let editorScmUnpushedSha = Font(Theme.Typography.editorScmUnpushedSha as CTFont)
}

extension NSFont {
  /// 等幅の段の字を、大きさはそのままに太さだけ替えた字（SwiftUI の `Font(CTFont)` は `weight` を受けないため、段の字から作る）。
  func monospacedWeight(_ weight: NSFont.Weight) -> NSFont {
    NSFont.monospacedSystemFont(ofSize: pointSize, weight: weight)
  }

  /// CSS の line-height（倍率）で 1 行が占める高さと、字の自然な行の高さ（文字の描画が置く 1 行の高さ）の差（行間に足す量）。
  func extraLeading(lineHeight multiple: CGFloat) -> CGFloat {
    max(0, pointSize * multiple - NSLayoutManager().defaultLineHeight(for: self))
  }
}
