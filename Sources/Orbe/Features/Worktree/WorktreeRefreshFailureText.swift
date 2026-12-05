import Foundation

/// 失敗の文言の導き方（モデルは事実だけを持つ）。
enum WorktreeRefreshFailureText {
  /// 落ちた段（git 語。訳さない）。
  static func step(_ failure: GitRefreshFailure) -> String {
    switch failure {
    case .fetch: return "fetch"
    case .fastForward: return "fast-forward"
    }
  }

  /// 理由。git が言い残した実質行はそのまま、打ち切りと分岐（git は黙る）は chrome の文で。
  static func reason(_ failure: GitRefreshFailure, upstream: GitUpstream, _ l10n: LocalizationStore)
    -> String
  {
    switch failure {
    case .fetch(.reason(let reason)), .fastForward(.some(.reason(let reason))): return reason
    case .fetch(.timedOut), .fastForward(.some(.timedOut)): return l10n.string(.gitTimedOut)
    case .fastForward(nil): return l10n.format(.worktreePaletteRefreshDiverged, upstream.short)
    }
  }
}
