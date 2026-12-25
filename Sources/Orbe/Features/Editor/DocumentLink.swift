import Foundation
import OrbeEditorCore

@MainActor
final class DocumentLink: RootFilesObserver {
  let files: RootFiles
  let document: EditorDocument
  private let path: String
  private let index: RootFiles.Version?
  private(set) var badge: GitStatus.Badge?
  var onBadgeChange: (() -> Void)?

  init(document: EditorDocument) {
    self.document = document
    path = GitWorktreeRoot.normalizedPath(document.url.path)
    files = RootFiles.shared(
      for: GitWorktreeRoot.root(of: (path as NSString).deletingLastPathComponent))
    index = files.relativePath(of: document.url).map {
      RootFiles.Version(path: $0, revision: .index)
    }
    files.addObserver(self, versions: Set(index.map { [$0] } ?? []))
    applyBaseline()
    badge = readBadge()
  }

  deinit {
    let files = self.files
    MainActor.assumeIsolated { files.removeObserver(self) }
  }

  private func applyBaseline() {
    document.baseline = index.flatMap { files.state(of: $0)?.text }
  }

  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {
    guard change.includes(path) else { return }
    document.reconcileWithDisk()
  }

  private func readBadge() -> GitStatus.Badge? {
    index.flatMap { files.status?.badge(of: $0.path) }
  }

  func rootFilesStatusDidChange(_ files: RootFiles) {
    let next = readBadge()
    guard next != badge else { return }
    badge = next
    onBadgeChange?()
  }

  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {
    guard version == index else { return }
    applyBaseline()
  }
}
