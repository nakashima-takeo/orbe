import Foundation

extension HarnessExtensionCatalogLoader {
  private typealias PluginLoad = (plugin: HarnessExtensionPlugin?, truncated: Bool)

  static func loadRegisteredPlugins(
    _ plugins: [HarnessRegisteredPluginLocation], layerPath: String,
    budget: inout Reader.LayerBudget
  ) -> PluginsLoad {
    let ordered = plugins.sorted { $0.id.utf8.lexicographicallyPrecedes($1.id.utf8) }
    var load = PluginsLoad()
    append(
      ordered.map { loadRegisteredPlugin($0, budget: &budget) }, to: &load, source: .user,
      path: layerPath)
    return load
  }

  static func loadPlugins(
    _ candidates: [Reader.Candidate], from pluginsReader: Reader, into load: inout PluginsLoad,
    budget: inout Reader.LayerBudget
  ) {
    append(
      candidates.map { loadPlugin($0, from: pluginsReader, budget: &budget) }, to: &load,
      source: pluginsReader.source, path: pluginsReader.rootPath)
  }

  private static func append(
    _ plugins: [PluginLoad], to load: inout PluginsLoad, source: HarnessExtensionSource,
    path: String
  ) {
    load.plugins += plugins.compactMap(\.plugin)
    guard plugins.contains(where: \.truncated) else { return }
    load.isListIncomplete = true
    load.diagnostics.append(
      HarnessExtensionLayerDiagnostic(
        source: source, plugin: nil, section: .plugins, path: path,
        diagnostic: .layerReadLimitExceeded()))
  }

  private static func loadRegisteredPlugin(
    _ location: HarnessRegisteredPluginLocation, budget: inout Reader.LayerBudget
  ) -> PluginLoad {
    let invalid = { (diagnostic: HarnessExtensionDiagnostic) in
      invalidPlugin(location.id, source: .user, path: location.folder, [diagnostic])
    }
    guard !budget.isExhausted else { return (invalid(.layerReadLimitExceeded()), true) }
    let item: HarnessMarketplaceItem?
    do {
      item = try location.marketplaceItemFile.map { try readMarketplaceItem($0, budget: &budget) }
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return (invalid(.layerReadLimitExceeded()), true)
    } catch let diagnostic as HarnessExtensionDiagnostic {
      return (invalid(diagnostic), false)
    } catch {
      let failure = (error as? HarnessFileConfinement.Failure) ?? .unreadable
      return (invalid(.fromConfinement(failure)), false)
    }
    let outcome = Reader.withRegisteredFolder(location.folder) {
      loadPluginBody($0, name: location.id, item: item, budget: &budget)
    }
    switch outcome {
    case .opened(let loaded): return loaded
    case .absent: return (invalid(.fromConfinement(.notFound)), false)
    case .failed(let failure): return (invalid(.fromConfinement(failure)), false)
    }
  }

  private static func readMarketplaceItem(
    _ path: String, budget: inout Reader.LayerBudget
  ) throws -> HarnessMarketplaceItem {
    let url = URL(fileURLWithPath: path)
    let outcome = Reader.withRegisteredFolder(url.deletingLastPathComponent().path) { reader in
      Result { try reader.readOptionalDirectFile(url.lastPathComponent, budget: &budget) }
    }
    switch outcome {
    case .opened(let result):
      guard let file = try result.get() else { throw HarnessFileConfinement.Failure.notFound }
      return try HarnessMarketplaceItem.parse(file.data).get()
    case .absent: throw HarnessFileConfinement.Failure.notFound
    case .failed(let failure): throw failure
    }
  }

  private static func loadPlugin(
    _ candidate: Reader.Candidate, from pluginsReader: Reader, budget: inout Reader.LayerBudget
  ) -> PluginLoad {
    let name = candidate.name
    let invalid = { (diagnostic: HarnessExtensionDiagnostic) in
      invalidPlugin(
        name, source: pluginsReader.source, path: pluginsReader.childPath(name), [diagnostic])
    }
    if let failure = candidate.prefailure {
      return (invalid(.fromConfinement(failure)), false)
    }
    guard HarnessIdentifier.isValidPluginName(name) else {
      let label = HarnessExtensionDiagnostic.safeLabel(name)
      return (invalid(.error(.invalidPluginName(name), "プラグイン名「\(label)」が規約に違反しています。")), false)
    }
    guard !budget.isExhausted else { return (invalid(.layerReadLimitExceeded()), true) }
    let outcome = pluginsReader.withSubdirectory(name) {
      loadPluginBody($0, name: name, item: nil, budget: &budget)
    }
    switch outcome {
    case .opened(let loaded):
      return loaded
    case .absent:
      return (nil, false)
    case .failed(let failure):
      return (invalid(.fromConfinement(failure)), false)
    }
  }

  private static func loadPluginBody(
    _ reader: Reader, name: String, item: HarnessMarketplaceItem?,
    budget: inout Reader.LayerBudget
  ) -> PluginLoad {
    let invalid = { (diagnostics: [HarnessExtensionDiagnostic]) in
      invalidPlugin(name, source: reader.source, path: reader.rootPath, diagnostics)
    }
    let selected: HarnessPluginDefinition?
    do {
      selected = try readManifest(reader, budget: &budget)
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return (invalid([.layerReadLimitExceeded()]), true)
    } catch {
      let failure = (error as? HarnessFileConfinement.Failure) ?? .unreadable
      return (invalid([.fromConfinement(failure)]), false)
    }
    if let outcome = selected?.outcome, outcome.manifest == nil {
      return (invalid(outcome.diagnostics), false)
    }
    let definition: HarnessPluginDefinition?
    switch HarnessPluginDefinition.combining(selected, with: item) {
    case .success(let combined): definition = combined
    case .failure(let diagnostic): return (invalid([diagnostic]), false)
    }
    let loaded = loadPackage(
      reader, plugin: name, layout: definition?.layout ?? .undeclaredPlugin, budget: &budget)
    var diagnostics = definition?.outcome.diagnostics ?? []
    for path in definition?.outcome.hookPaths ?? [] {
      guard let diagnostic = escapingHookDiagnostic(path, in: reader, budget: &budget) else {
        continue
      }
      HarnessExtensionDiagnostic.appendBounded(diagnostic, into: &diagnostics)
    }
    var unsupported = definition?.outcome.unsupportedComponents ?? []
    unsupported.formUnion(unsupportedComponents(in: reader))
    if loaded.hasUnsupportedHooks { unsupported.insert(.hooks) }
    for component in HarnessUnsupportedComponent.allCases where unsupported.contains(component) {
      HarnessExtensionDiagnostic.appendBounded(component.diagnostic, into: &diagnostics)
    }
    let plugin = HarnessExtensionPlugin(
      name: name, source: reader.source, resolvedRootPath: reader.rootPath,
      manifest: definition?.outcome.manifest, validity: .valid, diagnostics: diagnostics,
      package: loaded.package)
    return (plugin, false)
  }

  private static func readManifest(
    _ reader: Reader, budget: inout Reader.LayerBudget
  ) throws -> HarnessPluginDefinition? {
    for format in HarnessPluginFormat.allCases {
      guard let file = try reader.readOptionalFile(format.manifestPath, budget: &budget) else {
        continue
      }
      return HarnessPluginDefinition(
        format: format,
        outcome: HarnessPluginManifestParser.parse(data: file.data, path: format.manifestPath))
    }
    return nil
  }

  private static func escapingHookDiagnostic(
    _ path: String, in reader: Reader, budget: inout Reader.LayerBudget
  ) -> HarnessExtensionDiagnostic? {
    do {
      _ = try reader.resolveDeclaredPath(path, budget: &budget)
      return nil
    } catch HarnessFileConfinement.Failure.symlinkEscape {
      let label = HarnessExtensionDiagnostic.safeLabel(path)
      return .error(.symlinkEscape, "キー「hooks」で指定した「\(label)」は許可境界外を指しています。")
    } catch {
      return nil
    }
  }

  private static func unsupportedComponents(
    in reader: Reader
  ) -> Set<HarnessUnsupportedComponent> {
    var components = Set(
      HarnessUnsupportedComponent.allCases.filter {
        $0.rootEntry.map(reader.hasOptionalChild) ?? false
      })
    let hooks = reader.withSubdirectory("hooks") {
      $0.hasOptionalChild(HarnessHooksManifestParser.fileName)
    }
    if case .opened(true) = hooks { components.insert(.hooks) }
    return components
  }

  private static func invalidPlugin(
    _ name: String, source: HarnessExtensionSource, path: String,
    _ diagnostics: [HarnessExtensionDiagnostic]
  ) -> HarnessExtensionPlugin {
    HarnessExtensionPlugin(
      name: name, source: source, resolvedRootPath: path, manifest: nil, validity: .invalid,
      diagnostics: diagnostics, package: nil)
  }
}
