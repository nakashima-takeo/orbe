import Foundation

/// TopBar 設定歯車・ルートセクション見出し・ハーネス設定サブパレットの日英辞書。
extension L10n {
  static let harnessSettingsTable: [L10nKey: (ja: String, en: String)] = [
    // MARK: TopBar 設定歯車
    .chromeSettingsTooltip: ("設定 (⌘,)", "Settings (⌘,)"),

    // MARK: 設定パレット ルートセクション見出し
    .settingsSectionAppearance: ("外観", "Appearance"),
    .settingsSectionAgents: ("エージェント", "Agents"),
    .settingsSectionNotifications: ("通知", "Notifications"),
    .settingsSectionWorkflow: ("ワークフロー", "Workflow"),
    .settingsSectionHarness: ("ハーネス", "Harness"),
    .settingsSectionApp: ("アプリ", "App"),
  ]
}
