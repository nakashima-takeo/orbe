import Foundation

@MainActor
protocol RootFilesObserver: AnyObject {
  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change)
  func rootFilesStatusDidChange(_ files: RootFiles)
  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version)
  func rootFilesGitStateDidChange(_ files: RootFiles, remoteRefsChanged: Bool)
  func rootFilesNestedGitStateDidChange(_ files: RootFiles)
  func rootFilesDidResolve(_ files: RootFiles)
}

extension RootFilesObserver {
  func rootFilesGitStateDidChange(_ files: RootFiles, remoteRefsChanged: Bool) {}
  func rootFilesNestedGitStateDidChange(_ files: RootFiles) {}
  func rootFilesDidResolve(_ files: RootFiles) {}
}
