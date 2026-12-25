import Foundation

/// 分類レーンのうち `fetch --prune` の後に測るもの。各 worktree の「消してコミットが世界に残るか」と
/// 「停止している git 操作」を実測して集める。**判定はしない**——群への振り分けは
/// `WorktreeCleanClassifier` が純粋に行う。作業ツリーの汚れは別のレーン（`WorktreePaletteDataProvider+Status`）
/// が測る。
///
/// 占有・main worktree で inUse と判った行はプローブを省く（消せないと分かっている行に
/// プロセスを割かない）。実体が無い（prunable）行は停止中の操作を問わない——失うものが
/// 無いので、作業ツリー側の安全確認は自動的に満たす。
struct WorktreeCleanProber {
  let repo: GitRepo
  let defaultBranch: String
  /// gh ヒント由来の追加比較先（path → `["origin/<base>"]`）。判定へは `targets(for:)` が組んで渡す。
  var extraContainmentTargets: [String: [String]] = [:]

  /// この path の判定に渡す比較先リスト（先頭が既定ブランチ＝優先順）。**合成はここ 1 箇所**——
  /// 発行時台帳（`WorktreePaletteDataProvider.issuedProbeTargets`）は「何を渡したか」の記録なので、
  /// 呼び出し側が同じ式を組み直すと、比較先の出どころが増えたときに記録だけが黙ってずれる。
  func targets(for path: String) -> [String] {
    [defaultBranch] + (extraContainmentTargets[path] ?? [])
  }

  /// 実測を集めて path → 実測の辞書で返す。completion はメインで返る（`GitRunner` 契約）。
  func probe(
    worktrees: [GitWorktree], occupancies: [WorktreeOccupancy],
    completion: @escaping ([String: WorktreeCleanPostPruneProbe]) -> Void
  ) {
    let occupancy = WorktreeCleanClassifier.occupancies(
      worktreePaths: worktrees.map(\.path), from: occupancies)
    var probes: [String: WorktreeCleanPostPruneProbe] = [:]
    let group = DispatchGroup()
    for worktree in worktrees where !worktree.isMain && occupancy[worktree.path] == nil {
      probes[worktree.path] = WorktreeCleanPostPruneProbe()
      if !worktree.isPrunable {
        // 停止中の操作は gitdir の読み取りだけで決まる（subprocess を増やさない）ので同期で採る。
        probes[worktree.path]?.operation = GitWorktreeOperationProbe.detect(
          worktreeAt: worktree.path)
        group.enter()
        repo.unpushedSubmoduleCommitCount(at: worktree.path) { count in
          probes[worktree.path]?.submoduleCommits = count
          group.leave()
        }
        group.enter()
        repo.unreferencedCommitCount(at: worktree.path) { count in
          probes[worktree.path]?.unreferencedCommits = count
          group.leave()
        }
      }
      group.enter()
      // ブランチは完全 ref で渡す。短縮名は refs/tags が refs/heads より先に解決されるため、
      // 同名タグ（`v1.0` をタグとブランチの両方に切る運用等）があるとタグの指すコミットを
      // 判定してしまう。detached は oid のままで曖昧さが無い。
      repo.branchContainment(
        branchOrCommit: worktree.branch.map { "refs/heads/\($0)" } ?? worktree.head,
        targets: targets(for: worktree.path)
      ) { containment in
        probes[worktree.path]?.containment = containment
        group.leave()
      }
    }
    group.notify(queue: .main) { completion(probes) }
  }
}
