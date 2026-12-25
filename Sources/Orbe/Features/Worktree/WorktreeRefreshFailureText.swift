import Foundation

enum WorktreeRefreshFailureText {
  static func step(_ failure: GitRefreshFailure) -> String {
    switch failure {
    case .fetch: return "fetch"
    case .fastForward: return "fast-forward"
    }
  }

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
