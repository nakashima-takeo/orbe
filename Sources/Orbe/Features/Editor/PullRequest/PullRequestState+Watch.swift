import Foundation

extension PullRequestState {
  func observe() {
    guard isWatched, let repo else { return }
    let root = GitWorktreeRoot.normalizedPath(repo.root)
    if let files, files.root == root { return }
    unobserve()
    let files = RootFiles.shared(for: root)
    self.files = files
    files.addObserver(self)
    SourceControl.shared(for: root).addObserver(self)
  }

  func unobserve() {
    guard let files else { return }
    files.removeObserver(self)
    SourceControl.shared(for: files.root).removeObserver(self)
    self.files = nil
  }

  var trackedRefs: [String] {
    guard let content else { return [] }
    var refs: [String] = []
    if let headRemote { refs.append("refs/remotes/\(headRemote)/\(content.headRefName)") }
    if let baseTrackingRef { refs.append(baseTrackingRef) }
    return refs
  }

  var baseTrackingRef: String? {
    guard let fetchRemote, let content else { return nil }
    return "refs/remotes/\(fetchRemote)/\(content.baseRefName)"
  }

  func followResultsHead() {
    guard !isReading, let content, let head = results?.headCommit, head != content.headCommit,
      !seenHeads.contains(head)
    else { return }
    seenHeads.insert(head)
    reload()
  }
}

extension PullRequestState: RootFilesObserver {
  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {}

  func rootFilesDidResolve(_ files: RootFiles) {
    guard isWatched else { return }
    tracking.check { [weak self] in self?.reload() }
  }

  func rootFilesStatusDidChange(_ files: RootFiles) {}

  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {}

  func rootFilesGitStateDidChange(_ files: RootFiles, remoteRefsChanged: Bool) {
    guard remoteRefsChanged else { return }
    tracking.check { [weak self] in self?.reload() }
  }
}

extension PullRequestState: SourceControlObserver {
  func sourceControl(
    _ control: SourceControl, firstStepDidFinish operation: SourceControl.Operation,
    outcome: SourceControl.FirstStepOutcome
  ) {}

  func sourceControl(_ control: SourceControl, operationDidFinish kind: SourceControl.Kind) {
    guard kind.isNetwork else { return }
    reload()
  }
}
