import Foundation

/// 監視——根と git dir の変化を観測者に知らせ、取り直しを求める。
extension RootFiles {
  enum Change: Equatable {
    case paths(ChangedPaths)
    /// 取りこぼしがあった。全部見直す。
    case scanAll

    /// `path`（根の綴りの絶対パス）か、その祖先のフォルダが変わったか。フォルダを移すとフォルダ 1 件だけが届き、中のファイルは
    /// 届かない。
    func includes(_ path: String) -> Bool {
      switch self {
      case .paths(let changed): return changed.includes(path)
      case .scanAll: return true
      }
    }
  }

  /// 変わったパスの集まり。監視はディスクの綴りを、差分は git の綴りを持つので、照合は綴りの規則で行う。
  struct ChangedPaths: Equatable {
    /// 変わったパス（根の綴りの絶対パス）。
    let paths: Set<String>
    private let spelling: GitPathSpelling
    private let keys: Set<String>

    init(_ paths: Set<String>, spelling: GitPathSpelling) {
      self.paths = paths
      self.spelling = spelling
      keys = spelling.ignoresCase ? Set(paths.map(spelling.key)) : paths
    }

    fileprivate func includes(_ path: String) -> Bool {
      var candidate = spelling.key(path)
      while !keys.contains(candidate) {
        guard let slash = candidate.lastIndex(of: "/") else { return false }
        candidate = String(candidate[..<slash])
      }
      return true
    }
  }

  func watch(roots: [String], gitDirs: [String]) -> RepoWatcher? {
    RepoWatcher(roots: roots, gitDirs: gitDirs) { [weak self] batch in self?.handle(batch) }
  }

  private func handle(_ batch: RepoWatcher.Batch) {
    if batch.scanAll {
      notify { $0.rootFiles(self, filesDidChange: .scanAll) }
    } else if !batch.paths.isEmpty {
      let changed = ChangedPaths(batch.paths, spelling: spelling)
      notify { $0.rootFiles(self, filesDidChange: .paths(changed)) }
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
