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
    case .fetch(let failure), .fastForward(.some(let failure)): return failure.text(l10n)
    case .fastForward(nil): return l10n.format(.worktreePaletteRefreshDiverged, upstream.short)
    }
  }
}
