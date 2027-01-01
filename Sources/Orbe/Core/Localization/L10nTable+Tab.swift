import Foundation

extension L10n {
  static let tabTable: [L10nKey: (ja: String, en: String)] = [
    .tabMenuResetAgentState: ("エージェント状態をリセット", "Reset Agent State"),
    .tabMenuCancelInstruction: ("予約した指示を取り消す", "Cancel Queued Instruction"),
    .tabQueuedInstructionsLabel: ("予約した指示: %lld 件", "Queued instructions: %lld"),
  ]
}
