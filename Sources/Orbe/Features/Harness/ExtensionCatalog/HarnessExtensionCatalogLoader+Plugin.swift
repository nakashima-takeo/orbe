import Foundation

extension HarnessExtensionCatalogLoader {
  static func loadPlugins(
    _ candidates: [Reader.Candidate], from pluginsReader: Reader, into load: inout PluginsLoad,
    budget: inout Reader.LayerBudget
  ) {
    var truncated = false
    for candidate in candidates {
      let loaded = loadPlugin(candidate, from: pluginsReader, budget: &budget)
      truncated = truncated || loaded.truncated
      if let plugin = loaded.plugin {
        load.plugins.append(plugin)
      }
    }
    guard truncated else { return }
    load.isListIncomplete = true
    load.diagnostics.append(
      HarnessExtensionLayerDiagnostic(
        source: pluginsReader.source, plugin: nil, section: .plugins, path: pluginsReader.rootPath,
        diagnostic: .layerReadLimitExceeded()))
  }

  private static func loadPlugin(
    _ candidate: Reader.Candidate, from pluginsReader: Reader, budget: inout Reader.LayerBudget
  ) -> (plugin: HarnessExtensionPlugin?, truncated: Bool) {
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
    switch pluginsReader.withPluginRoot(name, { loadPluginBody($0, name: name, budget: &budget) }) {
    case .opened(let loaded):
      return loaded
    case .absent:
      return (nil, false)
    case .failed(let failure):
      return (invalid(.fromConfinement(failure)), false)
    }
  }

  private static func loadPluginBody(
    _ reader: Reader, name: String, budget: inout Reader.LayerBudget
  ) -> (plugin: HarnessExtensionPlugin?, truncated: Bool) {
    let invalid = { (diagnostics: [HarnessExtensionDiagnostic]) in
      invalidPlugin(name, source: reader.source, path: reader.rootPath, diagnostics)
    }
    let selected: (format: HarnessPluginFormat, outcome: HarnessPluginManifestParser.Outcome)?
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
    let layout = HarnessPackageLayout.plugin(
      format: selected?.format ?? .claude,
      declarations: selected?.outcome.declarations ?? HarnessPluginDeclarations())
    let loaded = loadPackage(reader, plugin: name, layout: layout, budget: &budget)
    var diagnostics = selected?.outcome.diagnostics ?? []
    for path in selected?.outcome.hookPaths ?? [] {
      guard let diagnostic = escapingHookDiagnostic(path, in: reader, budget: &budget) else {
        continue
      }
      HarnessExtensionDiagnostic.appendBounded(diagnostic, into: &diagnostics)
    }
    var unsupported = selected?.outcome.unsupportedComponents ?? []
    unsupported.formUnion(unsupportedComponents(in: reader))
    if loaded.hasUnsupportedHooks { unsupported.insert(.hooks) }
    for component in HarnessUnsupportedComponent.allCases where unsupported.contains(component) {
      HarnessExtensionDiagnostic.appendBounded(component.diagnostic, into: &diagnostics)
    }
    let plugin = HarnessExtensionPlugin(
      name: name, source: reader.source, resolvedRootPath: reader.rootPath,
      manifest: selected?.outcome.manifest, validity: .valid, diagnostics: diagnostics,
      package: loaded.package)
    return (plugin, false)
  }

  private static func readManifest(
    _ reader: Reader, budget: inout Reader.LayerBudget
  ) throws -> (format: HarnessPluginFormat, outcome: HarnessPluginManifestParser.Outcome)? {
    for format in HarnessPluginFormat.allCases {
      guard let file = try reader.readOptionalFile(format.manifestPath, budget: &budget) else {
        continue
      }
      return (
        format, HarnessPluginManifestParser.parse(data: file.data, path: format.manifestPath)
      )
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
