import Foundation

extension L10n {
  static let closedAgentsTable: [L10nKey: (ja: String, en: String)] = [
    .closedAgentsEmpty: (
      "この workspace で閉じたエージェントはありません", "No closed agents in this workspace"
    ),
    .closedAgentsHintRestore: ("復元", "Restore"),
    .closedAgentsHintSelect: ("選択", "Select"),
    .closedAgentsHintClose: ("閉じる", "Close"),
    .closedAgentsOriginGesture: ("自分で閉じた", "closed by you"),
    .closedAgentsOriginProcess: ("落ちた", "crashed"),
    .closedAgentsOriginAgent: ("終了した", "ended"),
    .closedAgentsOriginControlAPI: ("外部から閉じた", "closed via API"),
    .closedAgentsOriginUnresolved: ("resume できなかった", "could not resume"),
  ]
}
