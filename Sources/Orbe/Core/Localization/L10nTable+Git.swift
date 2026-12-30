import Foundation

extension L10n {
  static let gitTable: [L10nKey: (ja: String, en: String)] = [
    .gitTimedOut: ("git から応答が無いため中断しました", "Stopped: no response from git"),
    .gitHookFailed: ("%@ フックが終了コード %d で失敗しました", "The %@ hook failed with exit code %d"),
    .gitWorktreePathOccupied: (
      "作成先 %1$@ は既存の worktree（%2$@）が使用しています",
      "Destination %1$@ is already used by an existing worktree (%2$@)"
    ),
    .gitWorktreePathOccupiedDetached: (
      "作成先 %@ は既存の worktree（detached）が使用しています",
      "Destination %@ is already used by an existing worktree (detached)"
    ),
  ]
}
