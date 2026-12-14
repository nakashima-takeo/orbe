import Foundation

/// タブ追加メニュー（タブ行の連内「＋」から開くメニュー）の文言分冊。本体 `L10n.table` が結合する。
extension L10n {
  static let tabAddMenuTable: [L10nKey: (ja: String, en: String)] = [
    // %@＝連の名前（ブランチ名かフォルダ名）。
    .tabAddMenuHeading: ("%@ に追加", "Add to %@"),
    .tabAddMenuDefaultTag: ("既定", "default"),
    .tabAddMenuSetDefault: ("既定に", "Make default"),
    .tabAddMenuResumeSession: ("会話を再開", "Resume session"),
    .tabAddMenuHintOpen: ("開く", "Open"),
    .tabAddMenuHintClose: ("閉じる", "Close"),
  ]
}
