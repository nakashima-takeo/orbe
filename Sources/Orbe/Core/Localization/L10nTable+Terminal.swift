import Foundation

extension L10n {
  static let terminalTable: [L10nKey: (ja: String, en: String)] = [
    .terminalStatusPreparingTitle: ("端末の準備中", "Preparing Terminal"),
    .terminalStatusNotRespondingTitle: (
      "Orbe Terminal Host の応答なし",
      "Orbe Terminal Host Is Not Responding"
    ),
    .terminalStatusNotRespondingDetail: (
      "応答があると、自動で再開します。",
      "The terminal resumes automatically when it responds."
    ),
    .terminalStatusForceQuitDetail: (
      "強制終了すると、すべての端末のシェルと実行中のコマンドが終了します。",
      "Force quitting ends the shells and running commands in all terminals."
    ),
    .terminalStatusForceQuitAction: ("強制終了して開き直す", "Force Quit and Reopen"),
    .terminalStatusHostStoppedTitle: (
      "Orbe Terminal Host の停止",
      "Orbe Terminal Host Stopped"
    ),
    .terminalStatusHostStoppedDetail: (
      "予期しない終了が続いたため、端末を自動では開き直していません。",
      "It quit unexpectedly again, so terminals were not reopened automatically."
    ),
    .terminalStatusReopenAction: ("端末を開き直す", "Reopen Terminals"),
    .terminalStatusHostLaunchFailedTitle: (
      "Orbe Terminal Host の起動失敗",
      "Orbe Terminal Host Couldn’t Start"
    ),
    .terminalStatusHostNotBundledDetail: (
      "Orbe.app に必要なファイルがありません。Orbe をインストールし直してください。",
      "A required file is missing from Orbe.app. Reinstall Orbe."
    ),
    .terminalStatusHostEndsAtLaunchDetail: (
      "起動の直後に終了しました。次のフォルダーに書き込めることと、パスが長すぎないことを確認してください: %@",
      "It quit right after starting. Make sure this folder is writable and its path is not too long: %@"
    ),
    .terminalStatusRetryAction: ("再試行", "Retry"),
    .terminalStatusLaunchFailedTitle: ("端末の起動失敗", "Terminal Couldn’t Start"),
    .terminalStatusUnreadableInputDetail: (
      "ghostty の設定 input のファイルを読み込めません。",
      "The file set by “input” in the ghostty configuration can’t be read."
    ),
    .terminalStatusDisconnectedTitle: ("端末との接続の切断", "Terminal Disconnected"),
    .terminalStatusDisconnectedDetail: (
      "このタブを閉じると、シェルも終了します。",
      "Closing this tab also ends its shell."
    ),
    .terminalsReopenedTitle: ("端末の開き直し", "Terminals Reopened"),
    .terminalsReopenedMessage: (
      "Orbe Terminal Host が予期せず終了したため、すべての端末を開き直しました。実行中だったコマンドは終了しています。",
      "Orbe Terminal Host quit unexpectedly, so all terminals were reopened. Commands that were running have ended."
    ),
    .terminalsReopenedOK: ("OK", "OK"),
  ]
}
