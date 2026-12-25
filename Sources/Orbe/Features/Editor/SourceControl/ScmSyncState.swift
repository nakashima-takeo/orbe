import Foundation

struct ScmSyncState: Equatable {
  enum Action: Equatable {
    case sync(GitStatus.Divergence?)
    case upstreamGone(String)
    case publish
  }

  let action: Action
  let isEnabled: Bool

  init?(branch: GitStatus.Branch?, isNetworking: Bool) {
    guard let branch, branch.name != nil else { return nil }
    if let upstream = branch.upstream {
      if let divergence = upstream.divergence {
        action = .sync(divergence.ahead + divergence.behind > 0 ? divergence : nil)
      } else {
        action = .upstreamGone(upstream.name)
      }
    } else if branch.commit != nil {
      action = .publish
    } else {
      return nil
    }
    if case .upstreamGone = action {
      isEnabled = false
    } else {
      isEnabled = !isNetworking
    }
  }
}
