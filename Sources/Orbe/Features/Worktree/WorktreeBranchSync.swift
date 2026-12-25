import Foundation

struct WorktreeBranchSync: Equatable {
  let name: String
  let upstream: GitUpstream
  let ahead: Int
  let behind: Int

  var isFastForwardable: Bool { ahead == 0 && behind > 0 }

  static let trustedRemote = "origin"

  static func tracksTrustedRemote(_ branch: GitBranch) -> Bool {
    branch.upstream?.remote == trustedRemote
  }

  init?(_ branch: GitBranch) {
    guard Self.tracksTrustedRemote(branch), let upstream = branch.upstream,
      case .counts(let ahead, let behind) = upstream.track
    else { return nil }
    name = branch.name
    self.upstream = upstream
    self.ahead = ahead
    self.behind = behind
  }
}
