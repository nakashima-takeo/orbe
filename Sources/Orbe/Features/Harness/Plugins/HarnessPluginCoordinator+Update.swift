import Foundation

struct HarnessPluginUpdateResult: Equatable, Sendable {
  let previousCommit: String
  let commit: String
}

extension HarnessPluginCoordinator {
  func update(_ id: String) throws -> Task<HarnessPluginUpdateResult, Error> {
    try requireChangeable()
    let (plugin, gitHub) = try updatablePlugin(id)
    if let running = manualUpdates[id] { return running.task }
    abandonAutomaticUpdate(of: id)
    let progress = HarnessPluginProgress()
    let task = start { [self] in
      defer { manualUpdates[id] = nil }
      do {
        let result = try await update(plugin, from: gitHub, progress: progress)
        recordCheck(of: id, .success(result))
        return result
      } catch {
        recordCheck(of: id, .failure(.normalized(error)))
        throw error
      }
    }
    manualUpdates[id] = ManualUpdate(progress: progress, task: task)
    return task
  }

  private func update(
    _ plugin: HarnessRegisteredPlugin, from source: HarnessRegisteredPlugin.GitHub,
    progress: HarnessPluginProgress
  ) async throws -> HarnessPluginUpdateResult {
    let git = git(for: source.remote, .detached, progress: progress)
    let commit = try await git.commit(of: source.ref)
    if try await needsPackage(plugin, commit: commit) {
      let failures = try await install(
        commit, for: [plugin], using: git, progress: progress, isAccepted: { _ in true })
      if let error = failures[plugin.id] { throw error }
    }
    return HarnessPluginUpdateResult(previousCommit: source.commit, commit: commit)
  }

  func install(
    _ commit: String, for plugins: [HarnessRegisteredPlugin], using git: HarnessPluginGit,
    progress: HarnessPluginProgress,
    isAccepted: @escaping (HarnessRegisteredPlugin) -> Bool
  ) async throws -> [String: HarnessPluginError] {
    let staging = try openStaging()
    defer { closeStaging(staging) }
    let repository = try await git.fetch(commit, into: staging)
    var failures: [String: HarnessPluginError] = [:]
    var targets: [(plugin: HarnessRegisteredPlugin, target: HarnessPluginRepository.Target)] = []
    for plugin in plugins {
      guard let gitHub = plugin.gitHub else { continue }
      do {
        targets.append((plugin, try await repository.target(of: gitHub)))
      } catch {
        failures[plugin.id] = try Self.failure(error)
      }
    }
    guard !targets.isEmpty else { return failures }
    try await repository.fetchContents(of: targets.map(\.target))
    progress.enter(.verifying)
    for (number, (plugin, target)) in targets.enumerated() {
      do {
        let staged = try await repository.stage(target, number: number)
        try Task.checkCancellation()
        guard isAccepted(plugin) else { continue }
        try confirm(staged, from: repository, updating: plugin)
      } catch {
        failures[plugin.id] = try Self.failure(error)
      }
    }
    return failures
  }

  func place(
    _ staged: HarnessPluginRepository.StagedPackage, from repository: HarnessPluginRepository,
    as id: String
  ) throws {
    guard let package = HarnessPluginPackage(id: id, commit: repository.commit) else {
      throw HarnessPluginError.unavailable
    }
    do {
      try HarnessPluginPackageStore.place(
        staged.name, from: repository.staging.lastPathComponent, as: package)
    } catch {
      throw HarnessPluginError.normalized(error)
    }
  }

  private func needsPackage(
    _ plugin: HarnessRegisteredPlugin, commit: String
  ) async throws -> Bool {
    guard commit == plugin.gitHub?.commit, let location = plugin.location else { return true }
    return await Self.inBackground { (try? HarnessPluginVerification.verify(location)) == nil }
  }

  private func confirm(
    _ staged: HarnessPluginRepository.StagedPackage, from repository: HarnessPluginRepository,
    updating plugin: HarnessRegisteredPlugin
  ) throws {
    try requireChangeable()
    guard var current = configStore.registeredPlugin(plugin.id), var gitHub = current.gitHub,
      var expected = plugin.gitHub
    else { throw HarnessPluginError.registrationChanged(plugin.id) }
    expected.autoUpdate = gitHub.autoUpdate
    guard gitHub == expected else { throw HarnessPluginError.registrationChanged(plugin.id) }
    try place(staged, from: repository, as: plugin.id)
    gitHub.commit = repository.commit
    current.source = .gitHub(gitHub)
    current.updatedAt = Date()
    try save(current)
  }

  private static func failure(_ error: Error) throws -> HarnessPluginError {
    let error = HarnessPluginError.normalized(error)
    guard error != .cancelled else { throw error }
    return error
  }
}

extension HarnessPluginRepository {
  func target(of source: HarnessRegisteredPlugin.GitHub) async throws -> Target {
    guard let name = source.marketplacePlugin else {
      return Target(
        folder: source.subpath?.split(separator: "/").map(String.init) ?? [], item: nil)
    }
    guard let entry = try await marketplace(at: source.subpath)?.entry(named: name),
      case .folder(let folder) = entry.placement
    else { throw HarnessPluginError.itemNotFound(name) }
    return Target(folder: folder, item: entry.item)
  }
}
