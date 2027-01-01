import Foundation
import Observation
import os

@MainActor
@Observable
final class HarnessPluginProgress {
  enum Phase: Equatable {
    case fetching(percent: Int?)
    case verifying
  }

  private(set) var phase = Phase.fetching(percent: nil)
  var isCancelling = false

  func enter(_ phase: Phase) {
    self.phase = phase
  }
}

@MainActor
@Observable
final class HarnessPluginCoordinator {
  struct ManualUpdate {
    let progress: HarnessPluginProgress
    let task: Task<HarnessPluginUpdateResult, Error>
  }

  struct Check: Equatable {
    let at: Date
    let result: Result<HarnessPluginUpdateResult, HarnessPluginError>

    var error: HarnessPluginError? {
      if case .failure(let error) = result { return error }
      return nil
    }
  }

  private struct Work {
    let cancel: () -> Void
    let finished: () async -> Void
  }

  var manualUpdates: [String: ManualUpdate] = [:]
  var lastChecks: [String: Check] = [:]
  var unseenRegistrationFailures: [HarnessPluginRegistrationReport.Failure] = []
  @ObservationIgnored var automaticUpdates: [String: HarnessPluginAutomaticUpdate] = [:]
  @ObservationIgnored var sleepBeforeNextCheck: @Sendable (TimeInterval) async throws -> Void = {
    try await Task.sleep(for: .seconds($0))
  }
  @ObservationIgnored let configStore: HarnessConfigStore
  @ObservationIgnored let packageUsage: HarnessPluginPackageUsage
  @ObservationIgnored private let gitRunner: GitRunner
  @ObservationIgnored private let hasUsableDatabases: () -> Bool
  @ObservationIgnored private var isTerminating = false
  @ObservationIgnored private var works: [UUID: Work] = [:]
  @ObservationIgnored private var stagings: Set<String> = []
  @ObservationIgnored private var collection: Task<Void, Never>?
  @ObservationIgnored private var needsAnotherCollection = false
  @ObservationIgnored private var maintenance: Task<Void, Never>?

  init(
    configStore: HarnessConfigStore, packageUsage: HarnessPluginPackageUsage,
    gitRunner: GitRunner = .shared, hasUsableDatabases: @escaping () -> Bool
  ) {
    self.configStore = configStore
    self.packageUsage = packageUsage
    self.gitRunner = gitRunner
    self.hasUsableDatabases = hasUsableDatabases
    packageUsage.onRelease = { [weak self] in self?.collectUnused() }
  }

  var canChangeRegistrations: Bool { !isTerminating && hasUsableDatabases() }

  var hasPendingWork: Bool { !works.isEmpty || collection != nil }

  func requireChangeable() throws {
    guard canChangeRegistrations else { throw HarnessPluginError.unavailable }
  }

  func setAutoUpdate(_ id: String, _ enabled: Bool) throws {
    try requireChangeable()
    var plugin = try updatablePlugin(id).plugin
    guard case .gitHub(var gitHub) = plugin.source, gitHub.autoUpdate != enabled else { return }
    gitHub.autoUpdate = enabled
    plugin.source = .gitHub(gitHub)
    try save(plugin)
    if !enabled { abandonAutomaticUpdate(of: id) }
  }

  func unregister(_ id: String) throws {
    try requireChangeable()
    guard configStore.registeredPlugin(id) != nil else {
      throw HarnessPluginError.notRegistered(id)
    }
    do {
      try configStore.removeRegisteredPlugin(id)
    } catch {
      throw HarnessPluginError.normalized(error)
    }
    manualUpdates[id]?.task.cancel()
    abandonAutomaticUpdate(of: id)
    lastChecks[id] = nil
    collectUnused()
  }

  func updatablePlugin(
    _ id: String
  ) throws -> (plugin: HarnessRegisteredPlugin, gitHub: HarnessRegisteredPlugin.GitHub) {
    guard let plugin = configStore.registeredPlugin(id) else {
      throw HarnessPluginError.notRegistered(id)
    }
    guard let gitHub = plugin.gitHub else { throw HarnessPluginError.notUpdatable(id) }
    return (plugin, gitHub)
  }

  func git(
    for remote: HarnessPluginRemote, _ mode: HarnessPluginRequestMode,
    progress: HarnessPluginProgress
  ) -> HarnessPluginGit {
    HarnessPluginGit(remote: remote, mode: mode, runner: gitRunner) {
      progress.enter(.fetching(percent: $0))
    }
  }

  func recordCheck(
    of id: String, _ result: Result<HarnessPluginUpdateResult, HarnessPluginError>
  ) {
    guard result != .failure(.cancelled), configStore.registeredPlugin(id) != nil else { return }
    lastChecks[id] = Check(at: Date(), result: result)
  }

  @discardableResult
  func save(_ plugin: HarnessRegisteredPlugin) throws -> HarnessRegisteredPlugin {
    do {
      return try configStore.saveRegisteredPlugin(plugin)
    } catch {
      throw HarnessPluginError.normalized(error)
    }
  }

  func start<Value: Sendable>(
    _ body: @escaping @MainActor () async throws -> Value
  ) -> Task<Value, Error> {
    let id = UUID()
    let task = Task { @MainActor [weak self] in
      defer { self?.works[id] = nil }
      do {
        return try await body()
      } catch {
        throw HarnessPluginError.normalized(error)
      }
    }
    works[id] = Work(cancel: { task.cancel() }, finished: { _ = await task.result })
    return task
  }

  func openStaging() throws -> URL {
    let name = UUID().uuidString
    stagings.insert(name)
    do {
      return try HarnessPluginPackageStore.createStaging(name)
    } catch {
      stagings.remove(name)
      throw HarnessPluginError.normalized(error)
    }
  }

  func closeStaging(_ folder: URL) {
    stagings.remove(folder.lastPathComponent)
    collectUnused()
  }

  func collectUnused() {
    guard canChangeRegistrations else { return }
    guard collection == nil else {
      needsAnotherCollection = true
      return
    }
    collection = Task { @MainActor [weak self] in
      repeat {
        self?.needsAnotherCollection = false
        await self?.collectOnce()
      } while self?.needsAnotherCollection == true && self?.canChangeRegistrations == true
      self?.collection = nil
    }
  }

  func startMaintenance(updatesAutomatically: Bool) {
    guard maintenance == nil, canChangeRegistrations else { return }
    maintenance = Task { @MainActor [weak self, sleepBeforeNextCheck] in
      self?.collectUnused()
      await self?.collection?.value
      while updatesAutomatically, !Task.isCancelled {
        await self?.updateAutomatically()
        do { try await sleepBeforeNextCheck(Self.checkInterval) } catch { return }
      }
    }
  }

  func cancelAll() {
    isTerminating = true
    maintenance?.cancel()
    works.values.forEach { $0.cancel() }
    collection?.cancel()
  }

  func cancelAllAndWait() async {
    cancelAll()
    for work in Array(works.values) { await work.finished() }
    await collection?.value
    await maintenance?.value
  }

  private func collectOnce() async {
    let inventory = try? await Self.inBackground { try HarnessPluginPackageStore.inventory() }
    guard let inventory, canChangeRegistrations else { return }
    let referenced = Set(configStore.registeredPlugins.compactMap(\.package))
    var discarded = inventory.staging.filter { !stagings.contains($0) }
    for package in inventory.packages
    where !referenced.contains(package) && !packageUsage.isInUse(package) {
      do {
        discarded.append(try HarnessPluginPackageStore.retire(package))
      } catch {
        Log.harnessPlugin.warning(
          """
          failed to retire \(package.id, privacy: .private): \
          \(Log.errorSummary(error), privacy: .public) \
          (\(String(describing: error), privacy: .private))
          """)
      }
    }
    let referencedIds = Set(referenced.map(\.id))
    let unreferencedIds = inventory.ids.filter { !referencedIds.contains($0) }
    if !unreferencedIds.isEmpty {
      try? HarnessPluginPackageStore.removeEmptyFolders(of: unreferencedIds)
    }
    guard !discarded.isEmpty else { return }
    await Self.removeUnusedFolders(discarded) { error in
      Log.harnessPlugin.warning(
        """
        failed to remove unused folders: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
  }

  static func removeUnusedFolders(_ names: [String], reportFailure: (any Error) -> Void) async {
    do {
      try await inBackground { try HarnessPluginPackageStore.removeStaging(names) }
    } catch HarnessManagedDirectory.Failure.cancelled {
      return
    } catch {
      reportFailure(error)
    }
  }

  nonisolated static func inBackground<Value: Sendable>(
    _ work: @Sendable () throws -> Value
  ) async rethrows -> Value {
    try work()
  }
}
