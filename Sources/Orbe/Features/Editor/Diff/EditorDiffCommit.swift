import Foundation

/// コミット diff の出どころ——古い側は 1 つ目の親のコミットの版（初回コミットなら `.absent`、rename なら元のパス）、
/// 新しい側はそのコミットの版。両側とも読むだけ。
/// `RootFiles` の git 管理下判定が済む前に要求された場合は `rootFilesDidResolve` で読み始める。
@MainActor
final class EditorDiffCommit: EditorDiffSource {
  let id: EditorDiff.Key
  let commit: EditorDiff.CommitDiff
  var onChange: ((EditorDiff.SourceChange) -> Void)?

  private let files: RootFiles
  private var result: EditorDiff.Resolution?
  private var isLoading = false

  init(id: EditorDiff.Key, commit: EditorDiff.CommitDiff, files: RootFiles? = nil) {
    self.id = id
    self.commit = commit
    self.files = files ?? RootFiles.shared(for: id.root)
    self.files.addObserver(self)
  }

  deinit {
    let files = self.files
    if Thread.isMainThread {
      MainActor.assumeIsolated { files.removeObserver(self) }
    }
  }

  func resolve() -> EditorDiff.Resolution {
    if let result { return result }
    loadIfReady()
    return result ?? .wait
  }

  var isCaughtUp: Bool { result != nil }

  private func loadIfReady() {
    guard result == nil, !isLoading else { return }
    guard let repo = files.repo else {
      if files.isResolved { result = .unavailable(.failed) }
      return
    }
    isLoading = true
    let newPath = id.path
    guard let parent = commit.parent else {
      repo.version(of: newPath, atCommit: commit.oid) { [weak self] new in
        guard let self else { return }
        self.finish(old: .absent, new: new)
      }
      return
    }
    let oldPath = commit.originalPath ?? newPath
    var oldVersion: GitVersionText?
    var newVersion: GitVersionText?
    let settle: () -> Void = { [weak self] in
      guard let self, let old = oldVersion, let new = newVersion else { return }
      self.finish(old: old, new: new)
    }
    repo.version(of: oldPath, atCommit: parent) { version in
      oldVersion = version
      settle()
    }
    repo.version(of: newPath, atCommit: commit.oid) { version in
      newVersion = version
      settle()
    }
  }

  private func finish(old: GitVersionText, new: GitVersionText) {
    isLoading = false
    result = EditorDiff.resolution(old: old, new: new)
    onChange?(.material)
  }
}

extension EditorDiffCommit: RootFilesObserver {
  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {}
  func rootFilesStatusDidChange(_ files: RootFiles) {}
  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {}

  func rootFilesDidResolve(_ files: RootFiles) {
    guard result == nil, !isLoading else { return }
    loadIfReady()
    if result != nil { onChange?(.material) }
  }
}
