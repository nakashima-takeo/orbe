import Foundation

/// コミット diff の出どころ——古い側は 1 つ目の親のコミットの版（初回コミットなら `.absent`、rename なら元のパス）、
/// 新しい側はそのコミットの版。両側とも読むだけ。
/// `RootFiles` は未解決の待機中だけ保持・観測し、解決時と非表示化（`endWatching`）で即座に手放す。
@MainActor
final class EditorDiffCommit: EditorDiffSource {
  let id: EditorDiff.Key
  let commit: EditorDiff.CommitDiff
  var onChange: ((EditorDiff.SourceChange) -> Void)?

  private let injectedFiles: RootFiles?
  private var waitingFiles: RootFiles?
  private var result: EditorDiff.Resolution?
  private var isLoading = false

  init(id: EditorDiff.Key, commit: EditorDiff.CommitDiff, files: RootFiles? = nil) {
    self.id = id
    self.commit = commit
    self.injectedFiles = files
  }

  deinit {
    if let waitingFiles, Thread.isMainThread {
      MainActor.assumeIsolated { waitingFiles.removeObserver(self) }
    }
  }

  func beginWatching() {
    guard result == nil, !isLoading else { return }
    loadIfReady()
    if result != nil { onChange?(.material) }
  }

  func endWatching() {
    stopWaitingForFiles()
  }

  func resolve() -> EditorDiff.Resolution {
    if let result { return result }
    loadIfReady()
    return result ?? .wait
  }

  var isCaughtUp: Bool { result != nil }

  private func loadIfReady(using resolvedFiles: RootFiles? = nil) {
    guard result == nil, !isLoading else { return }
    let files = resolvedFiles ?? injectedFiles ?? waitingFiles ?? RootFiles.shared(for: id.root)
    guard files.isResolved else {
      startWaitingForFiles(files)
      return
    }
    stopWaitingForFiles()
    guard let repo = files.repo else {
      result = .unavailable(.failed)
      return
    }
    startLoad(in: repo)
  }

  private func startLoad(in repo: GitRepo) {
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

  private func startWaitingForFiles(_ files: RootFiles) {
    guard waitingFiles !== files else { return }
    stopWaitingForFiles()
    waitingFiles = files
    files.addObserver(self)
  }

  private func stopWaitingForFiles() {
    guard let files = waitingFiles else { return }
    waitingFiles = nil
    files.removeObserver(self)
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
    stopWaitingForFiles()
    guard result == nil, !isLoading else { return }
    loadIfReady(using: files)
    if result != nil { onChange?(.material) }
  }
}
