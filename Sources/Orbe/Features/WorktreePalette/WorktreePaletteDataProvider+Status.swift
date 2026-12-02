import Foundation

/// worktree 1 つの作業ツリーの汚れ（未コミットの変更と未追跡のファイル）の取得の状態。
enum WorktreeStatusState: Equatable {
  case fetching
  case loaded(GitWorktreeStatusCounts)
  /// 確かめられなかった（git が失敗した）。
  case unverified
}

/// 作業ツリーの汚れ（`git status` の件数）を取得する系統。Branches の一覧と掃除の画面（clean）の分類が、同じこの
/// 台帳（`worktreeStatuses`）を読む——同じ worktree に `git status` を 2 回実行せず、一覧と掃除の画面が別の時点の
/// 件数を出さない。
///
/// 取得するのは実体のある全 worktree（本体・タブ使用中を含む）。git の列挙が着地するたびに、台帳に無い path にだけ
/// 取得を発行する。fetch では取得し直さない（fetch は作業ツリーを変えない）。削除の完了でだけ台帳を捨てて取得し直す。
/// 削除の直前の安全確認（`WorktreeCleaner`）は、この台帳とは別に取り直す。
extension WorktreePaletteDataProvider {

  /// 台帳に無い、実体のある worktree へ取得を発行する。記録は発行の時点で置く（着地を待って記録すると、その間に
  /// 着地した次の列挙が同じ path へ二重に発行する）。列挙から消えた path の記録は削除する。
  func loadWorktreeStatuses(_ repo: GitRepo) {
    let present = Set(facts.worktrees.map(\.path))
    worktreeStatuses = worktreeStatuses.filter { present.contains($0.key) }
    let generation = statusGeneration
    for worktree in facts.worktrees
    where !worktree.isPrunable && worktreeStatuses[worktree.path] == nil {
      let path = worktree.path
      worktreeStatuses[path] = .fetching
      repo.worktreeStatusCounts(at: path) { [weak self] counts in
        guard let self, generation == self.statusGeneration,
          self.worktreeStatuses[path] == .fetching
        else { return }
        self.worktreeStatuses[path] = counts.map(WorktreeStatusState.loaded) ?? .unverified
        self.rebuild()
      }
    }
  }

  /// 台帳を捨てる（削除の完了）。世代を進め、捨てる前に発行した取得の結果が後から着地しても採らない。次に git の
  /// 列挙が着地したときに、全 worktree を取得し直す。
  func discardWorktreeStatuses() {
    worktreeStatuses = [:]
    statusGeneration += 1
  }

  /// 着地した件数（path → 件数）。取得中・確かめられなかった path は含まない。
  var landedWorktreeStatuses: [String: GitWorktreeStatusCounts] {
    worktreeStatuses.compactMapValues { state in
      guard case .loaded(let counts) = state else { return nil }
      return counts
    }
  }

  /// 掃除の画面が汚れを読む行（本体でない・タブの占有が無い・実体のある worktree）のうち、台帳に確定値（件数、または
  /// 確かめられなかった）がまだ無い path。台帳に記録が無い（未発行・捨てた直後）も取得中に含める——記録が無いことを
  /// 「確かめられなかった」と読むと、削除後の取得し直しの間に、安全群の行が確認群へ移る。安全群の行に一度だけ自動で
  /// 付く削除のチェックも、そこで失われる。掃除の画面が汚れを読まない行（本体・タブ使用中）の取得は数えない——
  /// 掃除の画面をそれらの取得で待たせる理由が無い。
  var cleanStatusPendingPaths: Set<String> {
    let occupied = WorktreeCleanClassifier.occupancies(
      worktreePaths: facts.worktrees.map(\.path), tabs: tabOccupancies)
    return Set(
      facts.worktrees.filter { worktree in
        guard !worktree.isMain, !worktree.isPrunable, occupied[worktree.path] == nil else {
          return false
        }
        switch worktreeStatuses[worktree.path] {
        case .loaded, .unverified: return false
        case .fetching, nil: return true
        }
      }.map(\.path))
  }
}
