import Foundation

enum ScmFailurePlace: Equatable {
  case popup
  case outside

  init?(_ failure: SourceControl.Failure?, isCommitPopupOpen: Bool) {
    guard let failure else { return nil }
    switch failure.kind {
    case .commit, .amend, .undo, .commitAndPush:
      self = isCommitPopupOpen ? .popup : .outside
    case .stage, .unstage, .discard, .pull, .push, .fetch, .sync, .publish:
      self = .outside
    }
  }
}
