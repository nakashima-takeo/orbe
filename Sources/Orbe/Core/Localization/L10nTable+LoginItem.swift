import Foundation

extension L10n {
  static let loginItemTable: [L10nKey: (ja: String, en: String)] = [
    .settingsLoginItemLabel: ("ログイン時に起動", "Open at Login"),
    .settingsLoginItemNote: ("画面を開かずに起動", "Opens without showing the window"),
    .settingsLoginItemDisabled: ("システム設定で無効", "Disabled in System Settings"),
    .settingsLoginItemDisabledNote: (
      "システム設定の「ログイン項目」で変更できます", "Change this in Login Items in System Settings"
    ),
    .settingsLoginItemChangeFailed: (
      "変更できませんでした。システム設定の「ログイン項目」で変更してください",
      "Couldn’t change this. Use Login Items in System Settings"
    ),
  ]
}
