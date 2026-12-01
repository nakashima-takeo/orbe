import Foundation

/// 監視——根と git dir の変化を観測者に知らせ、取り直しを求める。
extension RootFiles {
  enum Change: Equatable {
    /// 変わったパス（根の綴りの絶対パス）。
    case paths(Set<String>)
    /// 取りこぼしがあった。全部見直す。
    case scanAll

    func includes(_ path: String) -> Bool {
      switch self {
      case .paths(let paths): return paths.contains(path)
      case .scanAll: return true
      }
    }
  }

  func watch(roots: [String], gitDirs: [String]) -> RepoWatcher? {
    RepoWatcher(roots: roots, gitDirs: gitDirs) { [weak self] batch in self?.handle(batch) }
  }

  private func handle(_ batch: RepoWatcher.Batch) {
    if batch.scanAll {
      notify { $0.rootFiles(self, filesDidChange: .scanAll) }
    } else if !batch.paths.isEmpty {
      notify { $0.rootFiles(self, filesDidChange: .paths(batch.paths)) }
    }
    if repo != nil, batch.gitChanged {
      notify { $0.rootFilesGitStateDidChange(self, remoteRefsChanged: batch.remoteRefsChanged) }
    }
    if repo != nil, batch.nestedGitChanged {
      notify { $0.rootFilesNestedGitStateDidChange(self) }
    }
    requestStatusRefresh()
    // 入れ子の git dir の動きは親の index・HEAD を変えないので、版の本文は取り直さない。
    if batch.gitChanged || !batch.paths.isEmpty { requestVersionRefresh() }
  }
}
