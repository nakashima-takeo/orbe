import Foundation

@MainActor
final class HarnessPluginAutomaticUpdate {
  typealias Outcome = (commit: String, failures: [String: HarnessPluginError])

  private(set) var ids: Set<String>
  var task: Task<Outcome, Error>?

  init(_ ids: Set<String>) {
    self.ids = ids
  }

  func abandon(_ id: String) {
    ids.remove(id)
    if ids.isEmpty { task?.cancel() }
  }
}

extension HarnessPluginCoordinator {
  static let checkInterval: TimeInterval = 3600

  func updateAutomatically() async {
    var checked: Set<String> = []
    while !Task.isCancelled, canChangeRegistrations {
      let waiting = configStore.registeredPlugins.filter {
        $0.gitHub?.autoUpdate == true && !checked.contains($0.id) && manualUpdates[$0.id] == nil
      }
      guard let source = waiting.first?.gitHub else { return }
      let plugins = waiting.filter {
        $0.gitHub?.remote.url == source.remote.url && $0.gitHub?.ref == source.ref
      }
      checked.formUnion(plugins.map(\.id))
      await updateAutomatically(plugins, from: source)
    }
  }

  func abandonAutomaticUpdate(of id: String) {
    automaticUpdates.removeValue(forKey: id)?.abandon(id)
  }

  private func updateAutomatically(
    _ plugins: [HarnessRegisteredPlugin], from source: HarnessRegisteredPlugin.GitHub
  ) async {
    let update = HarnessPluginAutomaticUpdate(Set(plugins.map(\.id)))
    let task: Task<HarnessPluginAutomaticUpdate.Outcome, Error> = start { [self] in
      let progress = HarnessPluginProgress()
      let git = git(for: source.remote, .automatic, progress: progress)
      let commit = try await git.commit(of: source.ref)
      let outdated = plugins.filter { $0.gitHub?.commit != commit }
      guard !outdated.isEmpty else { return (commit, [:]) }
      let failures = try await install(
        commit, for: outdated, using: git, progress: progress,
        isAccepted: { update.ids.contains($0.id) })
      return (commit, failures)
    }
    update.task = task
    for plugin in plugins { automaticUpdates[plugin.id] = update }
    let result = await task.result.mapError(HarnessPluginError.normalized)
    for plugin in plugins where update.ids.contains(plugin.id) {
      automaticUpdates[plugin.id] = nil
      guard let previousCommit = plugin.gitHub?.commit else { continue }
      recordCheck(
        of: plugin.id,
        result.flatMap { outcome in
          if let error = outcome.failures[plugin.id] { return .failure(error) }
          return .success(.init(previousCommit: previousCommit, commit: outcome.commit))
        })
    }
  }
}
