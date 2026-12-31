import Foundation

struct HarnessPluginFetch: Sendable {
  let location: HarnessPluginRemoteLocation
  let repository: HarnessPluginRepository
  let marketplace: HarnessMarketplace?
}

struct HarnessPluginRegistrationReport: Sendable {
  struct Failure: Equatable, Sendable {
    let name: String
    let error: HarnessPluginError
  }

  var registered: [HarnessRegisteredPlugin] = []
  var failed: [Failure] = []
}

extension HarnessPluginCoordinator {
  private struct Candidate {
    let source: HarnessRegisteredPlugin.GitHub
    let target: HarnessPluginRepository.Target
  }

  func registerLocal(_ path: String) -> Task<HarnessRegisteredPlugin, Error> {
    start { [self] in
      try requireChangeable()
      let manifestName = try await Self.inBackground {
        try Self.verifiedManifestName(ofLocal: path)
      }
      var checked: [String: String]?
      var registeredId: String?
      while checked != localPaths {
        let paths = localPaths
        registeredId = await Self.inBackground {
          let folder = Self.realPath(path)
          return paths.first { Self.realPath($0.value) == folder }?.key
        }
        checked = paths
      }
      if let registeredId { throw HarnessPluginError.alreadyRegistered(registeredId) }
      try Task.checkCancellation()
      let names: [String?] = [manifestName, (path as NSString).lastPathComponent]
      return try add(.local(path: path), candidates: names.compactMap(\.self))
    }
  }

  func fetch(
    _ input: HarnessPluginRemoteInput, mode: HarnessPluginRequestMode,
    progress: HarnessPluginProgress
  ) -> Task<HarnessPluginFetch, Error> {
    start { [self] in
      try requireChangeable()
      let git = git(for: input.remote, mode, progress: progress)
      let location = try await git.locate(input.treePath)
      let staging = try openStaging()
      do {
        let repository = try await git.fetch(location.commit, into: staging)
        var marketplace = try await repository.marketplace(at: location.subpath)
        try Task.checkCancellation()
        if marketplace?.entries.contains(where: repository.contains) == false,
          repository.hasPluginManifest(at: location.subpath)
        {
          marketplace = nil
        }
        if marketplace?.entries.isEmpty == true { throw HarnessPluginError.noPlugin }
        return HarnessPluginFetch(
          location: location, repository: repository, marketplace: marketplace)
      } catch {
        closeStaging(staging)
        throw error
      }
    }
  }

  func discard(_ fetch: HarnessPluginFetch) {
    closeStaging(fetch.repository.staging)
  }

  func choices(in fetch: HarnessPluginFetch) -> [HarnessMarketplaceChoice]? {
    guard let marketplace = fetch.marketplace else { return nil }
    return marketplace.entries.map { entry in
      HarnessMarketplaceChoice(
        name: entry.name, description: entry.description, obstacle: obstacle(to: entry, in: fetch))
    }
  }

  func selectionRequired(for fetch: HarnessPluginFetch) -> [HarnessMarketplaceChoice]? {
    guard let choices = choices(in: fetch), choices.count != 1 || choices[0].obstacle != nil else {
      return nil
    }
    return choices
  }

  func register(
    _ fetch: HarnessPluginFetch, plugins: [String], autoUpdate: Bool,
    mode: HarnessPluginRequestMode, progress: HarnessPluginProgress
  ) -> Task<HarnessPluginRegistrationReport, Error> {
    start { [self] in
      defer { discard(fetch) }
      try requireChangeable()
      var report = HarnessPluginRegistrationReport()
      let candidates = try candidates(
        named: plugins, in: fetch, autoUpdate: autoUpdate, failures: &report.failed)
      guard !candidates.isEmpty else { return report }
      var repository = fetch.repository
      repository.git = git(for: fetch.location.remote, mode, progress: progress)
      try await repository.fetchContents(of: candidates.map(\.target))
      progress.enter(.verifying)
      for (number, candidate) in candidates.enumerated() {
        do {
          let staged = try await repository.stage(candidate.target, number: number)
          try Task.checkCancellation()
          report.registered.append(try confirm(staged, candidate, in: fetch))
        } catch {
          let error = HarnessPluginError.normalized(error)
          if error == .cancelled, !report.registered.isEmpty { return report }
          guard let name = candidate.source.marketplacePlugin, error != .cancelled else {
            throw error
          }
          report.failed.append(.init(name: name, error: error))
        }
      }
      return report
    }
  }

  func keepFailures(
    of registration: Task<HarnessPluginRegistrationReport, Error>, from fetch: HarnessPluginFetch
  ) {
    Task { @MainActor [weak self] in
      let result = await registration.result
      guard let self, !registration.isCancelled else { return }
      switch result {
      case .success(let report):
        unseenRegistrationFailures += report.failed
      case .failure(let error):
        unseenRegistrationFailures.append(
          .init(name: fetch.location.remote.displayName, error: .normalized(error)))
      }
    }
  }

  func takeUnseenRegistrationFailures() -> [HarnessPluginRegistrationReport.Failure] {
    defer { unseenRegistrationFailures = [] }
    return unseenRegistrationFailures
  }

  private var localPaths: [String: String] {
    configStore.registeredPlugins.reduce(into: [:]) { paths, plugin in
      if case .local(let path) = plugin.source { paths[plugin.id] = path }
    }
  }

  private func candidates(
    named names: [String], in fetch: HarnessPluginFetch, autoUpdate: Bool,
    failures: inout [HarnessPluginRegistrationReport.Failure]
  ) throws -> [Candidate] {
    guard let marketplace = fetch.marketplace else {
      guard names.isEmpty else { throw HarnessPluginError.singlePlugin }
      let source = source(of: fetch.location, item: nil, autoUpdate: autoUpdate)
      if let id = registeredId(of: source) { throw HarnessPluginError.alreadyRegistered(id) }
      let folder = fetch.location.subpath?.split(separator: "/").map(String.init) ?? []
      return [Candidate(source: source, target: .init(folder: folder, item: nil))]
    }
    let selected = names.isEmpty ? marketplace.entries.map(\.name) : names
    var seen: Set<String> = []
    return selected.compactMap { name in
      guard seen.insert(name).inserted else { return nil }
      guard let entry = marketplace.entry(named: name) else {
        failures.append(.init(name: name, error: .itemNotFound(name)))
        return nil
      }
      if let obstacle = obstacle(to: entry, in: fetch) {
        failures.append(.init(name: name, error: .itemUnavailable(obstacle)))
        return nil
      }
      guard case .folder(let folder) = entry.placement else { return nil }
      return Candidate(
        source: source(of: fetch.location, item: name, autoUpdate: autoUpdate),
        target: .init(folder: folder, item: entry.item))
    }
  }

  private func obstacle(
    to entry: HarnessMarketplace.Entry, in fetch: HarnessPluginFetch
  ) -> HarnessMarketplaceChoice.Obstacle? {
    switch entry.placement {
    case .otherSource(let source): return .otherSource(source)
    case .unresolvable: return .folderMissing
    case .folder(let folder):
      guard fetch.repository.tree.contains(folder: folder) else { return .folderMissing }
      let source = source(of: fetch.location, item: entry.name, autoUpdate: false)
      return registeredId(of: source) == nil ? nil : .registered
    }
  }

  private func source(
    of location: HarnessPluginRemoteLocation, item: String?, autoUpdate: Bool
  ) -> HarnessRegisteredPlugin.GitHub {
    HarnessRegisteredPlugin.GitHub(
      remote: location.remote, ref: location.ref, subpath: location.subpath,
      marketplacePlugin: item, commit: location.commit, autoUpdate: autoUpdate)
  }

  private func registeredId(of source: HarnessRegisteredPlugin.GitHub) -> String? {
    configStore.registeredPlugins.first {
      guard let registered = $0.gitHub else { return false }
      return registered.remote.isSameRepository(as: source.remote) && registered.ref == source.ref
        && registered.subpath == source.subpath
        && registered.marketplacePlugin == source.marketplacePlugin
    }?.id
  }

  private func confirm(
    _ staged: HarnessPluginRepository.StagedPackage, _ candidate: Candidate,
    in fetch: HarnessPluginFetch
  ) throws -> HarnessRegisteredPlugin {
    let source = candidate.source
    if let id = registeredId(of: source) { throw HarnessPluginError.alreadyRegistered(id) }
    let names: [String?] = [
      source.marketplacePlugin, staged.manifestName, candidate.target.folder.last,
      source.remote.repository,
    ]
    return try add(.gitHub(source), candidates: names.compactMap(\.self)) { id in
      try place(staged, from: fetch.repository, as: id)
    }
  }

  private func add(
    _ source: HarnessRegisteredPlugin.Source, candidates: [String],
    placing place: (String) throws -> Void = { _ in }
  ) throws -> HarnessRegisteredPlugin {
    try requireChangeable()
    let ids = Set(configStore.registeredPlugins.map(\.id))
    let id = HarnessPluginNaming.identifier(from: candidates, isTaken: ids.contains)
    try place(id)
    let now = Date()
    try save(HarnessRegisteredPlugin(id: id, source: source, registeredAt: now, updatedAt: now))
    guard let registered = configStore.registeredPlugin(id) else {
      throw HarnessPluginError.notRegistered(id)
    }
    return registered
  }

  nonisolated private static func verifiedManifestName(
    ofLocal path: String
  ) throws -> String? {
    guard HarnessRegisteredPlugin.isValidLocalPath(path) else {
      throw HarnessPluginError.invalidPlugin(path)
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    let isMarketplace = HarnessMarketplaceFormat.allCases.contains {
      FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.definitionPath).path)
    }
    let plugin: HarnessExtensionPlugin
    do {
      plugin = try HarnessPluginVerification.verify(
        HarnessRegisteredPluginLocation(id: "plugin", folder: path))
    } catch HarnessPluginError.noPlugin where isMarketplace {
      throw HarnessPluginError.marketplaceFolder
    }
    guard plugin.manifest != nil || !isMarketplace else {
      throw HarnessPluginError.marketplaceFolder
    }
    return plugin.manifest?.name
  }

  nonisolated private static func realPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}
