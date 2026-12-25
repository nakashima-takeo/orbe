import Foundation
import OrbeJobCore

/// 残ったかもしれないプロセスと、それが動いていたフォルダ。
struct LeftoverProcesses {
  let directory: String
  let note: String
}

/// 終わった実行の作業場を片付ける。
extension JobRunner {
  /// 作業場の片付けを、途中でやめる理由。
  private enum Refusal {
    case keep(String?)
    /// もう片付けてよい状態ではない。また片付けてよい状態になったら、始めからやり直す。
    case outdated
  }

  func reclaimWorktrees() {
    let repositories = Set(worktrees.values.map(\.repository))
    for repository in repositories.subtracting(reclaimingRepositories)
    where nextToReclaim(in: repository) != nil {
      reclaimingRepositories.insert(repository)
      Task {
        while let run = nextToReclaim(in: repository) { await reclaim(run) }
        reclaimingRepositories.remove(repository)
      }
    }
  }

  private func nextToReclaim(in repository: String) -> UUID? {
    worktrees.first { $0.value.repository == repository && isReclaimable($0.key) }?.key
  }

  private func isReclaimable(_ run: UUID) -> Bool {
    guard phase == .ready, !isQuitting, !isUnsaved, cancelReclaimRetry == nil,
      worktrees[run] != nil, runs[run] == nil, creations[run] == nil
    else { return false }
    do { return try !runsToContinue().contains(run) } catch {
      postponeReclaim()
      return false
    }
  }

  /// `job` の終わった実行の作業場に、まだ片付けていないものがある。呼ばれた実行の作業場は、いちばん外側の実行のジョブのものとする。
  func hasWorktreeToReclaim(of job: JobKey) -> Bool {
    worktrees.keys.contains { runs[$0] == nil && (try? store.outermostJob(of: $0)) == job }
  }

  /// 続いている実行が、これから続きを動かす、終わった実行。入れ子の先も含む。
  private func runsToContinue() throws -> Set<UUID> {
    var found: Set<UUID> = []
    var calls = runs.runs.flatMap(\.callsToContinue.values)
    while let id = calls.popLast() {
      guard runs[id] == nil, found.insert(id).inserted, let run = try store.run(id)?.run
      else { continue }
      calls += (try? run.get()).map { [UUID]($0.callsToContinue.values) } ?? []
    }
    return found
  }

  private func postponeReclaim() {
    guard cancelReclaimRetry == nil else { return }
    let retryAt = clock.now() + Self.saveRetryInterval
    cancelReclaimRetry = clock.schedule(retryAt, .main) { [weak self] in
      self?.cancelReclaimRetry = nil
      self?.reclaimWorktrees()
    }
  }

  private func reclaim(_ run: UUID) async {
    guard let worktree = worktrees[run] else { return }
    let policy: Policy?
    do { policy = try self.policy(for: worktree, of: run) } catch { return postponeReclaim() }
    let condition = worktree.condition(of: run)
    let isInterrupted = worktree.state != .ready && condition != .intact
    if !isInterrupted {
      guard let policy else { return keep(run, Self.unreadableDefinition) }
      if case .keep(let reason) = JobWorktree.verdict(policy.cleanup, after: policy.status) {
        return keep(run, reason)
      }
    }
    let repo = await git.repository(of: worktree)
    guard isReclaimable(run) else { return }
    guard let repo else {
      return keep(run, "could not open the repository \(worktree.repository)")
    }
    if isInterrupted || condition == .missing {
      finishRemoval(of: worktree, run, left: await git.discard(worktree, of: run, in: repo))
    } else if condition == .intact {
      await removeIfSafe(worktree, of: run, in: repo)
    } else {
      keep(run, "its link to the repository is broken")
    }
  }

  private static let unreadableDefinition = "the job definition cannot be read"

  private struct Policy {
    let cleanup: JobLocation.Cleanup
    /// 実行の終わり方。
    let status: JobRunStatus
  }

  /// 定義を読めなければ nil。
  private func policy(for worktree: JobWorktree, of run: UUID) throws -> Policy? {
    // 作っている途中で止まった作業場では、ステップは 1 つも動いていない。
    guard worktree.state != .creating else {
      return Policy(cleanup: .removeOnSuccess, status: .succeeded)
    }
    guard let stored = try store.run(run), case .success(let ended) = stored.run,
      case .worktree(_, let cleanup) = ended.definition.location
    else { return nil }
    return Policy(cleanup: cleanup, status: ended.status)
  }

  private func removeIfSafe(_ worktree: JobWorktree, of run: UUID, in repo: GitRepo) async {
    let removal: GitWorktreeRemoval<Refusal> = await git.remove(worktree, in: repo) { verdict in
      self.check(worktree, of: run, in: repo, verdict)
    }
    switch removal {
    case .removed:
      let left = await git.deleteUnusedBranch(of: worktree, run, in: repo)
      finishRemoval(of: worktree, run, left: [left].compactMap(\.self))
    case .refused(.keep(let reason)): keep(run, reason)
    case .refused(.outdated), .cancelled: return
    case .failed(let failure):
      guard worktree.condition(of: run) != .intact else {
        return keep(run, "could not remove it: \(failure.text)")
      }
      finishRemoval(
        of: worktree, run,
        left: await git.discard(worktree, of: run, in: repo, after: failure))
    }
  }

  /// 削除の順番が来てから、消してよいかを確かめる。
  private func check(
    _ worktree: JobWorktree, of run: UUID, in repo: GitRepo,
    _ verdict: @escaping (Refusal?) -> Void
  ) {
    guard isReclaimable(run) else { return verdict(.outdated) }
    // 調べている間に保存された変更は、調べた結果にも後の占有の確認にも出ないので、調べる前にも占有を見る。
    if let occupant = occupant(of: worktree, run) { return verdict(.keep(occupant)) }
    Task {
      let findings = await git.inspect(worktree, in: repo)
      // 調べている間にもタブは開くので、ここから削除を始めるまでは、メインスレッドを離れない。
      guard isReclaimable(run), worktree.condition(of: run) == .intact else {
        return verdict(.outdated)
      }
      do {
        guard let policy = try self.policy(for: worktree, of: run) else {
          return verdict(.keep(Self.unreadableDefinition))
        }
        let answer = JobWorktree.verdict(
          policy.cleanup, after: policy.status, occupant: occupant(of: worktree, run), findings)
        if case .keep(let reason) = answer { return verdict(.keep(reason)) }
        if worktree.state != .creating {
          try record(.init(worktrees: [run: worktree.with(.removing)]))
        }
        verdict(nil)
      } catch {
        postponeReclaim()
        verdict(.outdated)
      }
    }
  }

  /// 作業場を使っているもの。
  private func occupant(of worktree: JobWorktree, _ run: UUID) -> String? {
    let path = worktree.path
    let leftovers = WorktreeTabAssignment.contained(
      leftoverProcesses, path: \.directory, in: [path])
    if let note = leftovers[path]?.first?.note { return note }
    var usage = windowUsage()
    usage.jobs = foldersInUse(except: run)
    switch WorktreeCleanClassifier.occupancies(
      worktreePaths: [path], from: usage.occupancies)[path]
    {
    case .tab(let cwd, _): return "a tab is open in it: \(cwd)"
    case .unsavedDocument(let path): return "a document in it has unsaved changes: \(path)"
    case .job(let path): return "another job is using it: \(path)"
    case nil: return nil
    }
  }

  /// 続いている実行が使っているフォルダと、片付けの済んでいない作業場。`run` のものは除く。
  func foldersInUse(except run: UUID? = nil) -> [String] {
    runs.runs.filter { $0.id != run }.compactMap(\.directory)
      + worktrees.filter { $0.key != run }.map(\.value.path)
  }

  /// 確かめ終わってから、ここまでの間にやり直しを始めた実行の作業場は、また片付ける番が来るまで置いておく。
  private func keep(_ run: UUID, _ reason: String?) {
    guard isReclaimable(run), let worktree = worktrees[run] else { return }
    advance(worktrees: [run: worktree.with(.kept, reason: reason)])
  }

  private func finishRemoval(of worktree: JobWorktree, _ run: UUID, left: [String]) {
    advance(worktrees: [run: Self.record(ofRemoved: worktree, run, left: left)])
  }
}
