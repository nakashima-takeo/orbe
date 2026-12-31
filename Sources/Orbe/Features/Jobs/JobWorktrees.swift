import Foundation
import OrbeJobCore

@MainActor
final class JobWorktrees {
  struct Failure: Error, Equatable {
    let reason: String
    var left: [String] = []

    var text: String { ([reason] + left).joined(separator: "; ") }
  }

  struct Plan {
    let run: UUID
    let repo: GitRepo
    let worktree: JobWorktree
  }

  struct Request {
    let run: JobRun
    let base: String?
    let workspaceFolder: String
    let template: String
  }

  private let fetches = SharedBranchFetches()

  func plan(_ request: Request, handle: GitRunner.Handle) async throws -> Plan {
    try JobCommand.requireFolder(request.workspaceFolder)
    guard
      let repo = await Self.value({ GitRepo.open(cwd: request.workspaceFolder, completion: $0) })
    else {
      throw Failure(
        reason: "the workspace folder is not in a git working tree: \(request.workspaceFolder)")
    }
    let main = repo.mainWorktree
    let (commit, fetchFailure) = try await commit(of: request.base, in: repo, handle: handle)
    let branch = JobWorktree.branch(job: request.run.definition.id, run: request.run.id)
    let path = WorktreePathTemplate.resolve(
      template: request.template, repoPath: main,
      slug: WorktreePathTemplate.slug(forBranch: branch))
    guard !Self.isOccupied(path) else {
      throw Failure(reason: "the place for the worktree is already taken: \(path)")
    }
    return Plan(
      run: request.run.id, repo: repo,
      worktree: JobWorktree(
        state: .creating, repository: main, path: path, branch: branch,
        folder: Self.relativePath(of: request.workspaceFolder, in: repo.root), commit: commit,
        fetchFailure: fetchFailure))
  }

  func create(_ plan: Plan, handle: GitRunner.Handle) async throws {
    let worktree = plan.worktree
    let marked = GitMarkedWorktree(
      path: worktree.path, branch: worktree.branch, commit: worktree.commit,
      mainWorktree: worktree.repository, mark: .job(run: plan.run))
    let result: GitMarkedWorktreeResult<Failure> = await Self.value { completion in
      plan.repo.addWorktree(
        marked, handle: handle,
        validate: {
          (try? JobCommand.requireFolder(worktree.directory)) == nil
            ? "commit \(worktree.commit) has no folder \"\(worktree.folder)\"" : nil
        },
        onAbort: { abort, finish in
          let reason = Self.creationFailureReason(from: abort.failure)
          let folderLeft = Self.leftFolderNote(for: abort.folderDiscard, path: worktree.path)
          Task { @MainActor in
            let branchLeft = await self.deleteUnusedBranch(
              of: worktree, plan.run, in: plan.repo, holding: abort.lease)
            finish(Failure(reason: reason, left: [folderLeft, branchLeft].compactMap(\.self)))
          }
        },
        completion: completion)
    }
    switch result {
    case .cancelledBeforeEnter:
      throw Failure(reason: "stopped")
    case .aborted(let failure):
      throw failure
    case .added:
      if handle.isCancelled {
        let left = await discard(worktree, of: plan.run, in: plan.repo)
        throw Failure(reason: "stopped", left: left)
      }
    }
  }

  private nonisolated static func creationFailureReason(
    from failure: GitMarkedWorktreeFailure<String>
  ) -> String {
    switch failure {
    case .cancelled: "stopped"
    case .failed(let failure): "could not create the worktree: \(Self.text(failure))"
    case .rejected(let reason): reason
    }
  }

  private nonisolated static func leftFolderNote(
    for result: GitWorktreeDiscard, path: String, after failure: GitWorktreeCleanFailure? = nil
  ) -> String? {
    switch result {
    case .discarded: nil
    case .foreign: "\(path) is left: \(Self.unproven)"
    case .failed:
      ["could not remove \(path)", failure?.text].compactMap(\.self).joined(separator: ": ")
    }
  }

  func repository(of worktree: JobWorktree) async -> GitRepo? {
    await Self.value { GitRepo.open(mainWorktree: worktree.repository, completion: $0) }
  }

  private static func value<T>(_ body: (@escaping (T) -> Void) -> Void) async -> T {
    await withCheckedContinuation { continuation in body { continuation.resume(returning: $0) } }
  }

  nonisolated static func text(_ failure: GitFailure) -> String {
    switch failure {
    case .timedOut: "git did not respond"
    case .hook(let name, let status, let output):
      "the \(name) hook failed with exit code \(status)" + (output.isEmpty ? "" : ": \(output)")
    case .hookTimedOut(let name):
      "the \(name) hook was stopped after printing nothing for "
        + "\(Int(GitRunner.idleTimeout)) seconds"
    case .worktreePathOccupied(let path, let branch):
      "destination \(path) is already used by an existing worktree (\(branch ?? "detached"))"
    case .reason(let reason): reason
    }
  }

  private static func isOccupied(_ path: String) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: path)) != nil
  }

  private static func relativePath(of folder: String, in root: String) -> String {
    let root = GitWorktreeRoot.normalizedPath(root)
    let folder = GitWorktreeRoot.normalizedPath(folder)
    return folder.hasPrefix(root + "/") ? String(folder.dropFirst(root.count + 1)) : ""
  }
}

extension JobWorktrees {
  private func commit(
    of base: String?, in repo: GitRepo, handle: GitRunner.Handle
  ) async throws -> (commit: String, fetchFailure: String?) {
    let name = if let base { base } else { await Self.value(repo.defaultBranch) }
    let resolve = { (revision: String) in
      await Self.value { repo.commit(of: revision, handle: handle, completion: $0) }
    }
    let ref: GitRemoteBranchRef?
    if base == nil, let originRef = GitRemoteBranchRef.originBranch(name) {
      ref = originRef
    } else if let commit = await resolve("refs/heads/\(name)") {
      return (commit, nil)
    } else {
      ref = try await remoteBranch(name, in: repo)
    }
    var fetchFailure: String?
    if let ref {
      let fetched = await fetches.fetch(
        remote: ref.remote, branch: ref.branch, in: repo, handle: handle)
      switch fetched {
      case .tracked, nil: break
      case .failed(let failure): fetchFailure = "could not fetch \(name): \(Self.text(failure))"
      case .untracked:
        throw Failure(
          reason:
            "the fetch settings of remote \"\(ref.remote)\" do not include branch \"\(ref.branch)\"; "
            + "run git remote set-branches --add \(ref.remote) '*'")
      }
      if let commit = await resolve("refs/remotes/\(ref.name)") { return (commit, fetchFailure) }
    } else if let commit = await resolve(name) {
      return (commit, nil)
    }
    if handle.isCancelled { throw Failure(reason: "stopped") }
    let reason =
      base == nil
      ? "the default branch of the repository is unknown; set base in location"
      : "unknown base \"\(name)\""
    throw Failure(reason: [reason, fetchFailure].compactMap(\.self).joined(separator: "; "))
  }

  private func remoteBranch(_ name: String, in repo: GitRepo) async throws -> GitRemoteBranchRef? {
    guard name.unicodeScalars.contains("/") else { return nil }
    guard let remotes = await Self.value(repo.remoteNames) else {
      throw Failure(reason: "could not read the remotes of the repository")
    }
    return GitRemoteBranchRef.matching(name, in: remotes)
  }
}

extension JobWorktrees {
  func inspect(
    _ worktree: JobWorktree, in repo: GitRepo, holding lease: GitWorktreeQueue.Lease
  ) async -> JobWorktreeFindings {
    let path = worktree.path
    let status = await Self.value { repo.worktreeStatusCounts(at: path, completion: $0) }
    let worktrees = await Self.value { repo.worktrees(holding: lease, completion: $0) }
    return JobWorktreeFindings(
      listing: Self.listing(of: path, in: worktrees),
      unreferencedCommits: await Self.value {
        repo.unreferencedCommitCount(at: path, holding: lease, completion: $0)
      },
      submoduleCommits: await Self.value {
        repo.unpushedSubmoduleCommitCount(at: path, holding: lease, completion: $0)
      },
      changes: status.map { .init(uncommitted: $0.modified, untracked: $0.untracked) },
      operation: Self.operation(at: path))
  }

  private static func listing(
    of path: String, in worktrees: [GitWorktree]
  ) -> JobWorktreeFindings.Listing? {
    let root = GitWorktreeRoot.normalizedPath(path)
    let paths = worktrees.map { GitWorktreeRoot.normalizedPath(evenIfMissing: $0.path) }
    guard let own = paths.firstIndex(of: root) else { return nil }
    return .init(
      lock: worktrees[own].lockReason, innerWorktrees: paths.filter { $0.hasPrefix(root + "/") })
  }

  private static func operation(at path: String) -> JobWorktreeFindings.Operation? {
    switch GitWorktreeOperationProbe.detect(worktreeAt: path) {
    case .none: JobWorktreeFindings.Operation.none
    case .inProgress(let operation): .stopped(operation.name)
    case .unknown: nil
    }
  }

  func remove<Refusal>(
    _ worktree: JobWorktree, in repo: GitRepo,
    unless check:
      @escaping (_ lease: GitWorktreeQueue.Lease, _ verdict: @escaping (Refusal?) -> Void)
      -> Void
  ) async -> GitWorktreeRemoval<Refusal> {
    await Self.value { repo.removeWorktree(path: worktree.path, unless: check, completion: $0) }
  }

  func discard(
    _ worktree: JobWorktree, of run: UUID, in repo: GitRepo,
    after failure: GitWorktreeCleanFailure? = nil
  ) async -> [String] {
    let path = worktree.path
    let result = await Self.value {
      repo.discardWorktree(
        path: path, mark: .job(run: run),
        gitHasWritten: failure != nil || worktree.state == .removing,
        completion: $0)
    }
    let folder = Self.leftFolderNote(for: result, path: path, after: failure)
    let branchLeft = await deleteUnusedBranch(of: worktree, run, in: repo)
    return [folder, branchLeft].compactMap(\.self)
  }

  private nonisolated static let unproven = "it is not known to have been made by this run"

  func deleteUnusedBranch(
    of worktree: JobWorktree, _ run: UUID, in repo: GitRepo,
    holding lease: GitWorktreeQueue.Lease? = nil
  ) async -> String? {
    let branch = worktree.branch
    let tip = await Self.value { repo.commit(of: "refs/heads/\(branch)", completion: $0) }
    guard let tip else { return nil }
    guard await Self.value({ repo.hasMark(.job(run: run), onBranch: branch, completion: $0) })
    else { return "branch \(branch) is left: \(Self.unproven)" }
    let added = await Self.value {
      repo.commitCount(ofBranch: branch, since: worktree.commit, completion: $0)
    }
    guard let added else { return "branch \(branch) is left: could not count its commits" }
    guard added == 0 else {
      return "branch \(branch) is left with \(added == 1 ? "1 commit" : "\(added) commits")"
    }
    let worktrees = await Self.value { repo.worktrees(holding: lease, completion: $0) }
    guard !worktrees.isEmpty else {
      return "branch \(branch) is left: could not read the worktrees of the repository"
    }
    if let user = worktrees.first(where: { $0.branch == branch }) {
      return "branch \(branch) is left: it is checked out at \(user.path)"
    }
    let failure = await Self.value {
      repo.deleteBranch(name: branch, expectedOid: tip, completion: $0)
    }
    return failure.map { "branch \(branch) is left: \($0.text)" }
  }
}

extension GitCreationMark {
  static func job(run: UUID) -> Self { .init(creator: "job run \(run.uuidString)") }
}

extension JobWorktree {
  func condition(of run: UUID) -> GitWorktreeCondition {
    GitCreationMark.job(run: run).isOn(folder: path)
      ? GitWorktreeCondition(ofWorktreeAt: path) : .missing
  }
}

extension GitWorktreeCleanFailure {
  var text: String { timedOut && log.isEmpty ? JobWorktrees.text(.timedOut) : log }
}
