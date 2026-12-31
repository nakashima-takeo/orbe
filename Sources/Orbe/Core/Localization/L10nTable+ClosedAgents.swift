import Foundation

extension L10n {
  static let closedAgentsTable: [L10nKey: (ja: String, en: String)] = [
    .closedAgentsPlaceholder: ("閉じた会話を検索", "Search closed conversations"),
    .closedAgentsEmpty: (
      "この workspace で閉じた会話はありません", "No closed conversations in this workspace"
    ),
    .closedAgentsNoMatch: ("一致する会話はありません", "No matching conversations"),
    .closedAgentsHintRestore: ("再開", "Resume"),
    .closedAgentsHintSelect: ("選択", "Select"),
    .closedAgentsHintClose: ("閉じる", "Close"),
  ]
}
