import Foundation

/// Attention（パレット・メニューバー投影・グローバル ⌘⌘ の権限）ドメインの文言分冊。
/// 本体 `L10n.table` が結合する。
extension L10n {
  static let attentionTable: [L10nKey: (ja: String, en: String)] = [
    .attentionHintJump: ("そのタブへ移動", "Jump to tab"),
    .attentionHintSelect: ("選択", "Select"),
    .attentionHintClose: ("閉じる", "Close"),
    .attentionEmpty: ("対応するものはありません", "Nothing needs your attention"),
    // ④の working 減光集約 1 行。%lld＝件数・%@＝ワークスペース名の列挙（重複排除・出現順）。
    .menubarWorkingSummary: ("%lld 実行中 — %@", "%lld working — %@"),
    .menubarClickToTab: ("クリックでそのタブへ", "Click to jump to the tab"),
    .menubarOpenOrbe: ("orbe を開く", "Open orbe"),
    .menubarPermissionHint: (
      "背面からの ⌘⌘ はアクセシビリティ許可で使えます — クリックで設定へ",
      "⌘⌘ from the background needs Accessibility permission — click to open settings"
    ),
    // ジョブを知らせるピルの、状態の語。
    .menubarJobWaiting: ("確認待ち", "Waiting"),
    .menubarJobFailed: ("失敗", "Failed"),
    .menubarJobDone: ("完了", "Done"),
    .menubarJobStopped: ("起動停止", "Stopped"),
    .menubarJobCheckFailed: ("監視失敗", "Watch failed"),
    .menubarJobConditionError: ("条件の誤り", "Bad condition"),
    // 知らせた失敗のほかに、気づかれていない失敗が何件あるか。
    .menubarJobOthers: ("ほか %lld 件", "+%lld more"),
    .settingsGlobalCmdTapLabel: ("グローバル ⌘⌘（メニューバー）", "Global ⌘⌘ (menu bar)"),
    .settingsGlobalCmdTapGranted: ("有効", "Enabled"),
    .settingsGlobalCmdTapDenied: (
      "未許可 — ↵ でシステム設定を開く", "Not granted — ↵ opens System Settings"
    ),
    .settingsGlobalCmdTapRestartNote: (
      "付与後に反映されない場合は Orbe を再起動", "Restart Orbe if it doesn't take effect after granting"
    ),
  ]
}
