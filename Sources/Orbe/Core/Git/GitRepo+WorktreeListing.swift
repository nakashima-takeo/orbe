import Foundation

private struct WorktreeListing {
  var worktrees: [GitWorktree]
  var bisectCandidates: [(index: Int, name: String)] = []

  init(_ text: String, commonDir: String, handle: GitRunner.Handle) {
    worktrees = WorktreeParser.parse(text)
    lazy var registrations = GitWorktreeRegistrations(commonDir: commonDir)
    for (index, worktree) in worktrees.enumerated() {
      if handle.isCancelled { return }
      guard worktree.branchState == nil, !worktree.head.isEmpty else { continue }
      let gitDir = worktree.isMain ? commonDir : registrations?.uniqueGitDir(at: worktree.path)
      guard let gitDir else { continue }
      switch GitWorktreeOperationProbe.inProgressBranch(gitDir: gitDir) {
      case .rebase(let name): worktrees[index] = worktree.holdingBranchInProgress(name)
      case .bisectCandidate(let name): bisectCandidates.append((index, name))
      case nil: continue
      }
    }
  }
}

extension GitRepo {
  func worktrees(
    holding lease: GitWorktreeQueue.Lease? = nil,
    handle: GitRunner.Handle = .init(),
    waitsForTurn: Bool = true,
    completion: @escaping ([GitWorktree]) -> Void
  ) {
    listWorktrees(holding: lease, handle: handle, waitsForTurn: waitsForTurn) { result in
      completion((try? result.get()) ?? [])
    }
  }

  private func listWorktrees(
    holding lease: GitWorktreeQueue.Lease?, handle: GitRunner.Handle, waitsForTurn: Bool = true,
    completion: @escaping (Result<[GitWorktree], GitFailure>) -> Void
  ) {
    let args = ["worktree", "list"] + WorktreeParser.listOptions
    let list = { (acquired: Bool, leave: @escaping () -> Void) in
      let cancelled = GitFailure.reason("worktree listing cancelled")
      func finish(_ result: Result<[GitWorktree], GitFailure>) {
        leave()
        completion(handle.isCancelled ? .failure(cancelled) : result)
      }
      guard acquired, !handle.isCancelled else { return finish(.failure(cancelled)) }
      self.runner.run(
        args, cwd: self.root, handle: handle,
        transform: { output -> Result<WorktreeListing, GitFailure> in
          guard output.isSuccess else { return .failure(GitRepo.failure(from: output)) }
          return .success(
            WorktreeListing(output.stdoutText, commonDir: self.commonDir, handle: handle))
        },
        completion: { result in
          switch result {
          case .failure(let failure): finish(.failure(failure))
          case .success(let listing):
            self.resolveBisectBranches(listing, handle: handle) { finish(.success($0)) }
          }
        })
    }
    guard waitsForTurn else { return list(true, {}) }
    GitWorktreeQueue.read(worktreeQueueKey, handle: handle, holding: lease, body: list)
  }

  private func resolveBisectBranches(
    _ listing: WorktreeListing, handle: GitRunner.Handle,
    completion: @escaping ([GitWorktree]) -> Void
  ) {
    guard !listing.bisectCandidates.isEmpty else { return completion(listing.worktrees) }
    var worktrees = listing.worktrees
    let group = DispatchGroup()
    for (index, name) in listing.bisectCandidates {
      if handle.isCancelled { break }
      group.enter()
      runner.run(
        ["show-ref", "--verify", "--quiet", "--", "refs/heads/\(name)"], cwd: root,
        handle: handle
      ) { output in
        if output.isSuccess {
          worktrees[index] = worktrees[index].holdingBranchInProgress(name)
        }
        group.leave()
      }
    }
    group.notify(queue: .main) { completion(worktrees) }
  }

  func checkWorktreeDestination(
    at path: String, holding lease: GitWorktreeQueue.Lease? = nil,
    handle: GitRunner.Handle = .init(), completion: @escaping (Result<String, GitFailure>) -> Void
  ) {
    guard !path.isEmpty, !path.utf8.contains(0) else {
      return completion(.failure(.reason("invalid worktree path")))
    }
    let target = WorktreePathTemplate.lexicallyStandardized(
      path.utf8.first == UInt8(ascii: "/") ? path : "\(root)/\(path)")
    listWorktrees(holding: lease, handle: handle) { result in
      switch result {
      case .failure(let failure): completion(.failure(failure))
      case .success(let worktrees):
        DispatchQueue.global(qos: .userInitiated).async {
          let match = worktrees.first { GitWorktreeRoot.sameWorktreePath(target, $0.path) }
          DispatchQueue.main.async {
            guard !handle.isCancelled else {
              return completion(.failure(.reason("worktree listing cancelled")))
            }
            if let match {
              return completion(.failure(.worktreePathOccupied(path: target, branch: match.branch)))
            }
            completion(.success(target))
          }
        }
      }
    }
  }
}
