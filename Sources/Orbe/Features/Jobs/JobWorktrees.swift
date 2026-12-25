import Foundation
import OrbeJobCore

/// ジョブの作業場（専用の git worktree）の、git の側。作り、確かめ、消す。いつ何をするかと記録は、`JobRunner` が持つ。
@MainActor
final class JobWorktrees {
  struct Failure: Error, Equatable {
    let reason: String
    /// 片付けた後に残ったものの説明。
    var left: [String] = []

    var text: String { ([reason] + left).joined(separator: "; ") }
  }

  /// 場所と、もとにするコミットの決まった作業場。
  struct Plan {
    let run: UUID
    let repo: GitRepo
    /// 状態は `creating`。
    let worktree: JobWorktree
  }

  struct Request {
    let run: JobRun
    let base: String?
    let workspaceFolder: String
    /// 置き場所のテンプレート（設定 `worktree-dir`）。
    let template: String
  }

  private let fetches = SharedBranchFetches()

  /// 作業場の場所と、もとにするコミットを決める。返した時点で、その場所には何も無い。
  func plan(_ request: Request, handle: GitRunner.Handle) async throws -> Plan {
    try JobCommand.requireFolder(request.workspaceFolder)
    guard
      let repo = await Self.value({ GitRepo.open(cwd: request.workspaceFolder, completion: $0) })
    else {
      throw Failure(
        reason: "the workspace folder is not in a git working tree: \(request.workspaceFolder)")
    }
    guard let main = await Self.value(repo.worktrees).first(where: \.isMain)?.path else {
      throw Failure(reason: "could not read the worktrees of the repository")
    }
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

  /// 作業場を作る。作れないか、`handle` で止められたら、作りかけを片付けてエラーを投げる。
  func create(_ plan: Plan, handle: GitRunner.Handle) async throws {
    let worktree = plan.worktree
    let failure = await Self.value { completion in
      plan.repo.addWorktree(
        GitMarkedWorktree(
          path: worktree.path, branch: worktree.branch, commit: worktree.commit,
          mainWorktree: worktree.repository, mark: .job(run: plan.run)),
        handle: handle, completion: completion)
    }
    let reason: String
    if handle.isCancelled {
      reason = "stopped"
    } else if let failure {
      reason = "could not create the worktree: \(Self.text(failure))"
    } else if (try? JobCommand.requireFolder(worktree.directory)) == nil {
      reason = "commit \(worktree.commit) has no folder \"\(worktree.folder)\""
    } else {
      return
    }
    throw Failure(reason: reason, left: await discard(worktree, of: plan.run, in: plan.repo))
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
    case .reason(let reason): reason
    }
  }

  /// リンク切れのシンボリックリンクも、何かがあるとみなす。
  private static func isOccupied(_ path: String) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: path)) != nil
  }

  private static func relativePath(of folder: String, in root: String) -> String {
    let root = GitWorktreeRoot.normalizedPath(root)
    let folder = GitWorktreeRoot.normalizedPath(folder)
    return folder.hasPrefix(root + "/") ? String(folder.dropFirst(root.count + 1)) : ""
  }
}

// MARK: - もとにするコミット

extension JobWorktrees {
  /// 同じ名前なら、ローカルのブランチ、リモートのブランチ、タグやコミットの順に選ぶ。リモートのブランチだけは、先に fetch する。
  private func commit(
    of base: String?, in repo: GitRepo, handle: GitRunner.Handle
  ) async throws -> (commit: String, fetchFailure: String?) {
    let name = if let base { base } else { await Self.value(repo.defaultBranch) }
    let resolve = { (revision: String) in
      await Self.value { repo.commit(of: revision, handle: handle, completion: $0) }
    }
    if let commit = await resolve("refs/heads/\(name)") { return (commit, nil) }
    var fetchFailure: String?
    if let (remote, branch) = try await remoteBranch(name, in: repo) {
      let fetched = await fetches.fetch(remote: remote, branch: branch, in: repo, handle: handle)
      switch fetched {
      case .tracked, nil: break
      case .failed(let failure): fetchFailure = "could not fetch \(name): \(Self.text(failure))"
      case .untracked:
        throw Failure(
          reason: "the fetch settings of remote \"\(remote)\" do not include branch \"\(branch)\"; "
            + "run git remote set-branches --add \(remote) '*'")
      }
      if let commit = await resolve("refs/remotes/\(name)") { return (commit, fetchFailure) }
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

  /// `<リモート名>/<ブランチ名>` を分ける。リモート名も `/` を含みうるので、実在するリモートの名前と比べる。
  private func remoteBranch(
    _ name: String, in repo: GitRepo
  ) async throws -> (remote: String, branch: String)? {
    guard name.contains("/") else { return nil }
    guard let remotes = await Self.value(repo.remoteNames) else {
      throw Failure(reason: "could not read the remotes of the repository")
    }
    let remote = remotes.filter { name.hasPrefix($0 + "/") }.max { $0.count < $1.count }
    guard let remote, name.count > remote.count + 1 else { return nil }
    return (remote, String(name.dropFirst(remote.count + 1)))
  }
}

// MARK: - 確かめる・消す

extension JobWorktrees {
  /// 作業場を消すと失われるものを調べる。読むだけで、何も変えない。
  func inspect(_ worktree: JobWorktree, in repo: GitRepo) async -> JobWorktreeFindings {
    let path = worktree.path
    let status = await Self.value { repo.worktreeStatusCounts(at: path, completion: $0) }
    return JobWorktreeFindings(
      listing: Self.listing(of: path, in: await Self.value(repo.worktrees)),
      unreferencedCommits: await Self.value {
        repo.unreferencedCommitCount(at: path, completion: $0)
      },
      submoduleCommits: await Self.value {
        repo.unpushedSubmoduleCommitCount(at: path, completion: $0)
      },
      changes: status.map { .init(uncommitted: $0.modified, untracked: $0.untracked) },
      operation: Self.operation(at: path))
  }

  /// 一覧に作業場自身が無ければ、確かめられなかったとみなす。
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

  /// 順番が来たら `check` で確かめ、続けて作業場を消す。ブランチには触れない。
  func remove<Refusal>(
    _ worktree: JobWorktree, in repo: GitRepo,
    unless check: @escaping (_ verdict: @escaping (Refusal?) -> Void) -> Void
  ) async -> GitWorktreeRemoval<Refusal> {
    await Self.value { repo.removeWorktree(path: worktree.path, unless: check, completion: $0) }
  }

  /// 作成か削除の途中で止まった `run` の作業場と、使わなかったブランチを消す。`run` が作ったと確かめられないものは消さない。返すのは、
  /// 残ったものの説明。
  func discard(
    _ worktree: JobWorktree, of run: UUID, in repo: GitRepo,
    after failure: GitWorktreeCleanFailure? = nil
  ) async -> [String] {
    let path = worktree.path
    let result = await Self.value {
      repo.discardWorktree(
        path: path, mark: .job(run: run),
        gitHasWritten: failure != nil || worktree.state == .removing, completion: $0)
    }
    let folder: String? =
      switch result {
      case .discarded: nil
      case .foreign: "\(path) is left: \(Self.unproven)"
      case .failed:
        ["could not remove \(path)", failure?.text].compactMap(\.self).joined(separator: ": ")
      }
    return [folder, await deleteUnusedBranch(of: worktree, run, in: repo)].compactMap(\.self)
  }

  private static let unproven = "it is not known to have been made by this run"

  /// `run` が作り、その後にコミットが増えておらず、ほかの worktree も使っていないブランチを消す。残したら、その説明を返す。
  func deleteUnusedBranch(
    of worktree: JobWorktree, _ run: UUID, in repo: GitRepo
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
    let worktrees = await Self.value(repo.worktrees)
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
  /// 実物の状態。`run` が作ったと確かめられないフォルダが同じ場所にあれば、作業場は無いとみなす。
  func condition(of run: UUID) -> GitWorktreeCondition {
    GitCreationMark.job(run: run).isOn(folder: path)
      ? GitWorktreeCondition(ofWorktreeAt: path) : .missing
  }
}

extension GitWorktreeCleanFailure {
  var text: String { timedOut && log.isEmpty ? JobWorktrees.text(.timedOut) : log }
}
