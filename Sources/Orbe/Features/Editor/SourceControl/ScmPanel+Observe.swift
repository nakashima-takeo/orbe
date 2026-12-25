import Foundation

extension ScmPanel: RootFilesObserver {
  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {}

  func rootFilesStatusDidChange(_ files: RootFiles) {
    statusDidChange()
  }

  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {}

  func rootFilesGitStateDidChange(_ files: RootFiles, remoteRefsChanged: Bool) {
    if remoteRefsChanged { autoFetch?.remoteRefsMayHaveMoved(by: self) }
    readGraphAndHead(remoteRefsMayHaveMoved: remoteRefsChanged)
  }

  func rootFilesDidResolve(_ files: RootFiles) {
    resolveManaged()
    readGraphAndHead(remoteRefsMayHaveMoved: true)
  }
}

extension ScmPanel: SourceControlObserver {
  func sourceControl(_ control: SourceControl, operationDidFinish kind: SourceControl.Kind) {
    readGraphAndHead(remoteRefsMayHaveMoved: kind.isNetwork)
  }
}
