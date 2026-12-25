import Foundation

struct ScmCommitState: Equatable {
  let canCommit: Bool
  let canAmend: Bool
  let canCommitAndPush: Bool
  let canUndo: Bool
  let canNetwork: Bool

  init(
    staged: Int, committable: Int, branch: GitStatus.Branch?, messageIsBlank: Bool,
    isNetworking: Bool, isCommitting: Bool, isHeadPushed: Bool?
  ) {
    canCommit = (staged > 0 || committable > 0) && !messageIsBlank && !isCommitting
    canNetwork = !isNetworking
    let rewritable =
      branch?.commit != nil && isHeadPushed == false && !isCommitting && !isNetworking
    canAmend = rewritable && (staged > 0 || committable > 0 || !messageIsBlank)
    canUndo = rewritable
    canCommitAndPush = canCommit && !isNetworking
  }
}
