import Foundation

/// 同じリモートのブランチの fetch が走っていれば、その結果を共有する。同時に走らせると、先に ref を更新した 1 つのほかは失敗する。
@MainActor
final class SharedBranchFetches {
  private struct Key: Hashable {
    let repository: String
    let remote: String
    let branch: String
  }

  private final class Fetch {
    let handle = GitRunner.Handle()
    var waiters: [Waiter] = []
  }

  private var fetches: [Key: Fetch] = [:]

  /// `handle` で止めたら、待つのをやめて nil を返す。待っている呼び出し元がいなくなった fetch は止める。
  func fetch(
    remote: String, branch: String, in repo: GitRepo, handle: GitRunner.Handle
  ) async -> GitRemoteBranchFetch? {
    let key = Key(repository: repo.commonDir, remote: remote, branch: branch)
    return await withCheckedContinuation { continuation in
      let waiter = Waiter(handle, continuation) { [weak self] in self?.leave($0, key) }
      guard handle.attach(waiter) else { return continuation.resume(returning: nil) }
      let fetch = fetches[key] ?? start(key, in: repo)
      fetch.waiters.append(waiter)
    }
  }

  private func start(_ key: Key, in repo: GitRepo) -> Fetch {
    let fetch = Fetch()
    fetches[key] = fetch
    repo.fetchRemoteBranch(
      remote: key.remote, branch: key.branch, environment: GitRunner.unattendedEnvironment,
      handle: fetch.handle
    ) { [self] result in
      if fetches[key] === fetch { fetches[key] = nil }
      for waiter in fetch.waiters { waiter.finish(result) }
      fetch.waiters = []
    }
    return fetch
  }

  private func leave(_ waiter: Waiter, _ key: Key) {
    guard let fetch = fetches[key], let index = fetch.waiters.firstIndex(where: { $0 === waiter })
    else { return }
    fetch.waiters.remove(at: index)
    waiter.finish(nil)
    guard fetch.waiters.isEmpty else { return }
    fetches[key] = nil
    fetch.handle.cancel()
  }

  @MainActor
  private final class Waiter: GitCancellable {
    private let handle: GitRunner.Handle
    private let continuation: CheckedContinuation<GitRemoteBranchFetch?, Never>
    private let onCancel: (Waiter) -> Void

    init(
      _ handle: GitRunner.Handle,
      _ continuation: CheckedContinuation<GitRemoteBranchFetch?, Never>,
      onCancel: @escaping (Waiter) -> Void
    ) {
      self.handle = handle
      self.continuation = continuation
      self.onCancel = onCancel
    }

    nonisolated func cancel() {
      DispatchQueue.main.async { MainActor.assumeIsolated { self.onCancel(self) } }
    }

    func finish(_ result: GitRemoteBranchFetch?) {
      handle.detach(self)
      continuation.resume(returning: result)
    }
  }
}
