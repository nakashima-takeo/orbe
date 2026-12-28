import Foundation
import OrbeJobCore

struct LeftoverProcesses {
  let directory: String
  let note: String
}

extension JobRunner {
  private enum Refusal {
    case keep(String?)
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

  func hasWorktreeToReclaim(of job: JobKey) -> Bool {
    worktrees.keys.contains { runs[$0] == nil && (try? store.outermostJob(of: $0)) == job }
  }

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
    let status: JobRunStatus
  }

  private func policy(for worktree: JobWorktree, of run: UUID) throws -> Policy? {
    guard worktree.state != .creating else {
      return Policy(cleanup: .removeOnSuccess, status: .succeeded)
    }
    guard let stored = try store.run(run), case .success(let ended) = stored.run,
      case .worktree(_, let cleanup) = ended.definition.location
    else { return nil }
    return Policy(cleanup: cleanup, status: ended.status)
  }

  private func removeIfSafe(_ worktree: JobWorktree, of run: UUID, in repo: GitRepo) async {
    let removal: GitWorktreeRemoval<Refusal> = await git.remove(
      worktree, in: repo
    ) { lease, verdict in
      self.check(worktree, of: run, in: repo, holding: lease, verdict)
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

  private func check(
    _ worktree: JobWorktree, of run: UUID, in repo: GitRepo,
    holding lease: GitWorktreeQueue.Lease,
    _ verdict: @escaping (Refusal?) -> Void
  ) {
    guard isReclaimable(run) else { return verdict(.outdated) }
    if let occupant = occupant(of: worktree, run) { return verdict(.keep(occupant)) }
    Task {
      let findings = await git.inspect(worktree, in: repo, holding: lease)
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

  func foldersInUse(except run: UUID? = nil) -> [String] {
    runs.runs.filter { $0.id != run }.compactMap(\.directory)
      + worktrees.filter { $0.key != run }.map(\.value.path)
  }

  private func keep(_ run: UUID, _ reason: String?) {
    guard isReclaimable(run), let worktree = worktrees[run] else { return }
    advance(worktrees: [run: worktree.with(.kept, reason: reason)])
  }

  private func finishRemoval(of worktree: JobWorktree, _ run: UUID, left: [String]) {
    advance(worktrees: [run: Self.record(ofRemoved: worktree, run, left: left)])
  }
}
