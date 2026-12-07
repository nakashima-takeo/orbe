import Foundation

/// ハーネスの表示名・Attention 文言・終了／閉鎖確認の文言分冊。本体 `L10n.table` が結合する。
extension L10n {
  static let harnessTable: [L10nKey: (ja: String, en: String)] = [
    .harnessAgentName: ("ハーネス", "Harness"),
    .harnessAttentionDeadlock: (
      "子セッションが親の応答待ちで停止しています",
      "Child sessions are waiting for parent response"
    ),
    .harnessAttentionTurnFailed: ("ターンが失敗しました", "Turn failed"),
    .harnessAttentionInquiryCount: ("%lld 件", "%lld"),
    .quitConfirmHarnessTitle: (
      "実行中のハーネス会話があります",
      "A harness conversation is still running"
    ),
    .quitConfirmHarnessMessage: (
      "終了すると稼働中・待ち中の会話は中断され、ここまでの履歴は保存されます。",
      "Quitting will interrupt active or waiting conversations. History up to this point will be saved."
    ),
    .quitConfirmBothTitle: (
      "実行中のプロセスとハーネス会話があります",
      "Processes and harness conversations are still running"
    ),
    .quitConfirmBothMessage: (
      "終了すると実行中のプロセスと会話は中断されます。ハーネス会話の履歴は保存されます。",
      "Quitting will interrupt running processes and conversations. Harness conversation history will be saved."
    ),
    .harnessCloseConfirmTabTitle: (
      "実行中のハーネス会話があります",
      "A harness conversation is still running"
    ),
    .harnessCloseConfirmTabMessage: (
      "閉じると稼働中・待ち中の会話は中断され、ここまでの履歴は保存されます。",
      "Closing will interrupt active or waiting work. History up to this point will be saved."
    ),
    .harnessCloseConfirmClose: ("閉じる", "Close"),
    .harnessCloseConfirmWorkspaceTitleOne: (
      "この workspace に実行中のハーネス会話があります",
      "A harness conversation is still running in this workspace"
    ),
    .harnessCloseConfirmWorkspaceTitleOther: (
      "この workspace に %lld 件の実行中のハーネス会話があります",
      "%lld harness conversations are still running in this workspace"
    ),
    .harnessCloseConfirmWorkspaceMessage: (
      "削除すると稼働中・待ち中の会話は中断され、ここまでの履歴は保存されます。",
      "Removing this workspace will interrupt active or waiting work. History up to this point will be saved."
    ),
    .harnessCloseConfirmRemoveWorkspace: ("削除", "Remove"),
  ]
}
