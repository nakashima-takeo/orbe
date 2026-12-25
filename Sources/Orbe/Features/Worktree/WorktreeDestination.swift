import Foundation

enum WorktreeDestination: Equatable {
  case directory(path: String)
  case localBranch(name: String)
  case remoteBranch(name: String, existingWorktree: String?)
  case newBranch(name: String, base: WorktreeBase)
}

enum WorktreeBase: Equatable {
  case ref(String)
  case defaultBranch
}
