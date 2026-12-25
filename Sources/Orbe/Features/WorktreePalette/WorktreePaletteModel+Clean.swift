import Foundation

extension WorktreePaletteModel {

  var cleanCandidateCount: Int? { classification.map(WorktreeCleanClassifier.candidateCount) }

  func executeClean() {
    guard activePane == .list, clean.canExecute else { return }
    let requests = clean.requests()
    onCleanExecute(requests, clean.beginRun(requests))
  }

  func confirmClean() {
    guard activePane == .list else { return }
    switch clean.phase {
    case .selecting:
      clean.toggleAtCursor()
    case .deleting:
      break
    case .failed:
      retryClean()
    }
  }

  func retryClean(at path: String? = nil) {
    guard clean.phase == .failed else { return }
    let requests = clean.retryRequests(path: path)
    guard !requests.isEmpty, let token = clean.runToken else { return }
    onCleanExecute(requests, token)
  }

  func cycleCleanBranch() {
    guard activePane == .list else { return }
    clean.cycleBranchChoice()
  }

  func exitOrCancelClean() {
    switch clean.phase {
    case .deleting: clean.cancelRun()
    case .selecting, .failed: onDismiss()
    }
  }

  func openCleanFailure() {
    guard clean.phase == .failed, let path = clean.openableFailurePath else { return }
    onOpenWorktree(path)
  }

  func openCleanFailure(at path: String) {
    guard clean.phase == .failed, clean.selectFailure(path: path) else { return }
    openCleanFailure()
  }

  func settleCleanRun() {
    guard clean.failedCount == 0 else { return clean.markLanded() }
    clean.endRun()
  }
}
