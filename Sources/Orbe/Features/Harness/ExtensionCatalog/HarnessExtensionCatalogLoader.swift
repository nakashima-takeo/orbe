import Foundation

struct HarnessExtensionRuntimeLoadResult: Equatable, Sendable {
  let repositoryTarget: HarnessRepositoryTarget?
  let runtime: HarnessExtensionRuntimeView
}

enum HarnessExtensionCatalogLoader {
  struct PluginsLoad: Equatable, Sendable {
    var plugins: [HarnessExtensionPlugin] = []
    var isListIncomplete = false
    var diagnostics: [HarnessExtensionLayerDiagnostic] = []

    var incomplete: Bool {
      isListIncomplete || plugins.contains { $0.package?.incomplete ?? false }
    }
  }

  struct LayerLoad: Equatable, Sendable {
    let source: HarnessExtensionSource
    var standalone: HarnessExtensionPackage
    var plugins = PluginsLoad()
    var diagnostics: [HarnessExtensionLayerDiagnostic] = []

    var incomplete: Bool {
      standalone.incomplete || plugins.incomplete
    }

    static func absent(source: HarnessExtensionSource, path: String) -> LayerLoad {
      LayerLoad(source: source, standalone: .empty(source: source, path: path, incomplete: false))
    }

    static func failed(
      source: HarnessExtensionSource, path: String, diagnostic: HarnessExtensionDiagnostic
    ) -> LayerLoad {
      LayerLoad(
        source: source,
        standalone: .empty(source: source, path: path, incomplete: true),
        plugins: PluginsLoad(isListIncomplete: true),
        diagnostics: [
          HarnessExtensionLayerDiagnostic(
            source: source, plugin: nil, section: .root, path: path, diagnostic: diagnostic)
        ])
    }
  }

  struct LoadedLayers: Equatable, Sendable {
    let repositoryTarget: HarnessRepositoryTarget?
    let policy: HarnessExtensionCatalogPolicy
    let user: LayerLoad
    let repository: LayerLoad?
    let userDisabledPlugins: PluginsLoad?
    let repositoryDisabledPlugins: PluginsLoad?
    let untrustedRepository: LayerLoad?
  }

  private struct LayerOutcome {
    let layer: LayerLoad
    let excludedPlugins: PluginsLoad?
  }

  static func loadRuntime(
    userRoot: URL = HomeFolder.url,
    repositoryPath: String?,
    policyForTarget: (HarnessRepositoryTarget?) -> HarnessExtensionCatalogPolicy
  ) -> HarnessExtensionRuntimeLoadResult {
    let target = repositoryPath.flatMap(HarnessRepositoryTarget.resolve(path:))
    return runtimeResult(
      load(
        userRoot: userRoot, target: target, unresolvedPath: target == nil ? repositoryPath : nil,
        policy: policyForTarget(target), inspects: false))
  }

  static func loadRuntime(
    userRoot: URL = HomeFolder.url,
    repositoryTarget: HarnessRepositoryTarget,
    policy: HarnessExtensionCatalogPolicy
  ) -> HarnessExtensionRuntimeLoadResult {
    runtimeResult(
      load(
        userRoot: userRoot, target: repositoryTarget, unresolvedPath: nil, policy: policy,
        inspects: false))
  }

  static func loadForInspection(
    userRoot: URL = HomeFolder.url,
    repositoryPath: String?,
    policyForTarget: (HarnessRepositoryTarget?) -> HarnessExtensionCatalogPolicy
  ) -> HarnessExtensionCatalog {
    let target = repositoryPath.flatMap(HarnessRepositoryTarget.resolve(path:))
    return HarnessExtensionCatalogResolver.catalog(
      load(
        userRoot: userRoot, target: target, unresolvedPath: target == nil ? repositoryPath : nil,
        policy: policyForTarget(target), inspects: true))
  }

  static func loadForInspection(
    userRoot: URL = HomeFolder.url,
    repositoryTarget: HarnessRepositoryTarget,
    policy: HarnessExtensionCatalogPolicy
  ) -> HarnessExtensionCatalog {
    HarnessExtensionCatalogResolver.catalog(
      load(
        userRoot: userRoot, target: repositoryTarget, unresolvedPath: nil, policy: policy,
        inspects: true))
  }

  static func loadForInspection(
    userRoot: URL = HomeFolder.url,
    unresolvedRepositoryPath: String,
    policy: HarnessExtensionCatalogPolicy
  ) -> HarnessExtensionCatalog {
    HarnessExtensionCatalogResolver.catalog(
      load(
        userRoot: userRoot, target: nil, unresolvedPath: unresolvedRepositoryPath, policy: policy,
        inspects: true))
  }

  static func hasAnyPotentialHooksManifest(
    userRoot: URL = HomeFolder.url,
    repositoryPath: String?,
    policyForTarget: (HarnessRepositoryTarget?) -> HarnessExtensionCatalogPolicy
  ) -> Bool {
    let target = repositoryPath.flatMap(HarnessRepositoryTarget.resolve(path:))
    let policy = policyForTarget(target)
    let hasHooks = { (reader: HarnessExtensionPackageReader) in
      reader.hasOptionalChild(HarnessHooksManifestParser.fileName)
    }
    if case .opened(true) = HarnessExtensionPackageReader.withUserRoot(userRoot, hasHooks) {
      return true
    }
    let registered = policy.registeredPlugins.filter { !policy.disabledPlugins.contains($0.id) }
    for plugin in registered {
      let outcome = HarnessExtensionPackageReader.withRegisteredFolder(plugin.folder, hasHooks)
      if case .opened(true) = outcome { return true }
    }
    guard let target, policy.isRepositoryTrusted else { return false }
    let repository = HarnessExtensionPackageReader.withRepositoryRoot(target) {
      hasHooks($0) || pluginMayHaveHooks(in: $0, excluded: policy.disabledPlugins)
    }
    if case .opened(true) = repository { return true }
    return false
  }

  private static func pluginMayHaveHooks(
    in reader: HarnessExtensionPackageReader, excluded: Set<String>
  ) -> Bool {
    let outcome = reader.withSubdirectory("plugins") { pluginsReader -> Bool in
      let scan = pluginsReader.scanPlugins()
      if scan.incomplete { return true }
      return scan.candidates.contains { candidate in
        guard candidate.prefailure == nil, !excluded.contains(candidate.name),
          HarnessIdentifier.isValidPluginName(candidate.name)
        else { return false }
        let plugin = pluginsReader.withSubdirectory(candidate.name) {
          $0.hasOptionalChild(HarnessHooksManifestParser.fileName)
        }
        if case .opened(true) = plugin { return true }
        return false
      }
    }
    if case .opened(true) = outcome { return true }
    return false
  }

  private static func runtimeResult(_ layers: LoadedLayers) -> HarnessExtensionRuntimeLoadResult {
    HarnessExtensionRuntimeLoadResult(
      repositoryTarget: layers.repositoryTarget,
      runtime: HarnessExtensionCatalogResolver.runtimeView(layers))
  }

  private static func load(
    userRoot: URL,
    target: HarnessRepositoryTarget?,
    unresolvedPath: String?,
    policy: HarnessExtensionCatalogPolicy,
    inspects: Bool
  ) -> LoadedLayers {
    let disabled = policy.disabledPlugins
    let user = loadUserLayer(userRoot, policy: policy, loadsExcluded: inspects)
    var repository: LayerOutcome?
    var untrustedRepository: LayerLoad?
    if let target {
      if policy.isRepositoryTrusted {
        repository = loadRepositoryLayer(target, excluded: disabled, loadsExcluded: inspects)
      } else if inspects {
        untrustedRepository = loadRepositoryLayer(target, excluded: [], loadsExcluded: false).layer
      }
    } else if let unresolvedPath {
      let failed = LayerLoad.failed(
        source: .repository, path: unresolvedPath,
        diagnostic: .error(.unreadable, "リポジトリパスを解決できません。"))
      repository = LayerOutcome(layer: failed, excludedPlugins: nil)
    }
    return LoadedLayers(
      repositoryTarget: target, policy: policy, user: user.layer, repository: repository?.layer,
      userDisabledPlugins: user.excludedPlugins,
      repositoryDisabledPlugins: repository?.excludedPlugins,
      untrustedRepository: untrustedRepository)
  }

  private static func loadUserLayer(
    _ userRoot: URL, policy: HarnessExtensionCatalogPolicy, loadsExcluded: Bool
  ) -> LayerOutcome {
    let path =
      HarnessExtensionPackageReader.validatedUserRootPath(userRoot).map(
        HarnessExtensionPackageReader.canonicalizeResolvedPath) ?? userRoot.absoluteString
    var budget = HarnessExtensionPackageReader.LayerBudget()
    let outcome = HarnessExtensionPackageReader.withUserRoot(userRoot) {
      standaloneLayer($0, budget: &budget)
    }
    var layer = unwrap(outcome, source: .user, path: path)
    if case .unavailable(let reason) = policy {
      let detail = HarnessExtensionDiagnostic.safeLabel(reason)
      layer.plugins = PluginsLoad(
        isListIncomplete: true,
        diagnostics: [
          HarnessExtensionLayerDiagnostic(
            source: .user, plugin: nil, section: .plugins, path: path,
            diagnostic: .error(.unreadable, "登録したプラグインを読み込めません（\(detail)）。"))
        ])
      return LayerOutcome(layer: layer, excludedPlugins: loadsExcluded ? PluginsLoad() : nil)
    }
    let registered = Dictionary(grouping: policy.registeredPlugins) {
      policy.disabledPlugins.contains($0.id)
    }
    layer.plugins = loadRegisteredPlugins(
      registered[false] ?? [], layerPath: path, budget: &budget)
    guard loadsExcluded else { return LayerOutcome(layer: layer, excludedPlugins: nil) }
    var excludedBudget = HarnessExtensionPackageReader.LayerBudget()
    let excluded = loadRegisteredPlugins(
      registered[true] ?? [], layerPath: path, budget: &excludedBudget)
    return LayerOutcome(layer: layer, excludedPlugins: excluded)
  }

  private static func loadRepositoryLayer(
    _ target: HarnessRepositoryTarget, excluded: Set<String>, loadsExcluded: Bool
  ) -> LayerOutcome {
    var excludedPlugins = loadsExcluded ? PluginsLoad() : nil
    let outcome = HarnessExtensionPackageReader.withRepositoryRoot(target) { reader in
      var budget = HarnessExtensionPackageReader.LayerBudget()
      var layer = standaloneLayer(reader, budget: &budget)
      loadRepositoryPlugins(
        in: reader, excluded: excluded, into: &layer.plugins, excludedPlugins: &excludedPlugins,
        budget: &budget)
      return layer
    }
    let layer = unwrap(
      outcome, source: .repository,
      path: HarnessExtensionPackageReader.joinedPath(target.worktreeRoot, ".orbe"))
    return LayerOutcome(layer: layer, excludedPlugins: excludedPlugins)
  }

  private static func unwrap(
    _ outcome: HarnessExtensionPackageReader.Opened<LayerLoad>, source: HarnessExtensionSource,
    path: String
  ) -> LayerLoad {
    switch outcome {
    case .opened(let layer): layer
    case .absent: .absent(source: source, path: path)
    case .failed(let failure):
      .failed(source: source, path: path, diagnostic: .fromConfinement(failure))
    }
  }

  private static func standaloneLayer(
    _ reader: HarnessExtensionPackageReader,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> LayerLoad {
    LayerLoad(
      source: reader.source,
      standalone: loadPackage(reader, plugin: nil, layout: .standalone, budget: &budget).package)
  }

  private static func loadRepositoryPlugins(
    in reader: HarnessExtensionPackageReader, excluded: Set<String>, into load: inout PluginsLoad,
    excludedPlugins: inout PluginsLoad?, budget: inout HarnessExtensionPackageReader.LayerBudget
  ) {
    let pluginsPath = reader.childPath("plugins")
    let outcome = reader.withSubdirectory("plugins") { pluginsReader in
      let scan = pluginsReader.scanPlugins()
      load.isListIncomplete = scan.incomplete
      load.diagnostics = scan.diagnostics.map {
        HarnessExtensionLayerDiagnostic(
          source: reader.source, plugin: nil, section: .plugins, path: pluginsPath, diagnostic: $0)
      }
      let partition = Dictionary(grouping: scan.candidates) { excluded.contains($0.name) }
      loadPlugins(partition[false] ?? [], from: pluginsReader, into: &load, budget: &budget)
      guard var loaded = excludedPlugins else { return }
      var excludedBudget = HarnessExtensionPackageReader.LayerBudget()
      loadPlugins(
        partition[true] ?? [], from: pluginsReader, into: &loaded, budget: &excludedBudget)
      excludedPlugins = loaded
    }
    if case .failed(let failure) = outcome {
      load.isListIncomplete = true
      load.diagnostics.append(
        HarnessExtensionLayerDiagnostic(
          source: reader.source, plugin: nil, section: .plugins, path: pluginsPath,
          diagnostic: .fromConfinement(failure)))
    }
  }
}
