import Foundation

extension BranchPullRequest: RootFilesObserver {
  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {}

  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {}

  func rootFilesDidResolve(_ files: RootFiles) {
    reload()
  }

  func rootFilesStatusDidChange(_ files: RootFiles) {
    let name = files.status?.branch?.name
    if name != branch || awaitingStatus { return reload() }
    head = files.status?.branch?.commit
    countDrift()
  }

  func rootFilesGitStateDidChange(_ files: RootFiles, remoteRefsChanged: Bool) {
    guard remoteRefsChanged else { return }
    tracking.check { [weak self] in self?.reload() }
  }
}

extension BranchPullRequest: SourceControlObserver {
  func sourceControl(
    _ control: SourceControl, firstStepDidFinish operation: SourceControl.Operation,
    outcome: SourceControl.FirstStepOutcome
  ) {}

  func sourceControl(_ control: SourceControl, operationDidFinish kind: SourceControl.Kind) {
    guard kind.isNetwork else { return }
    reload()
  }
}

extension BranchPullRequest: PullRequestStateObserver {
  func pullRequestStateDidChange(_ state: PullRequestState) {
    readingFailuresDidChange()
    countDrift()
    notify()
    if let base = self.state?.baseTrackingRef, tracking.lacks(base) { tracking.record() }
  }
}
