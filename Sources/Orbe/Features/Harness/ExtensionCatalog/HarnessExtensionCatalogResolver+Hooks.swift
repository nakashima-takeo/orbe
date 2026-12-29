import Foundation

extension HarnessExtensionCatalogResolver {
  static func standaloneHookEntries(
    _ package: HarnessExtensionPackage, isTrusted: Bool
  ) -> [HarnessExtensionHookEntry] {
    let layerActive = package.source == .user || isTrusted
    return package.hooks.map {
      HarnessExtensionHookEntry(handler: $0, isActive: layerActive && $0.validity == .valid)
    }
  }

  static func runtimeHooks(_ layers: LoadedLayers) -> [HarnessExtensionRuntimeHook] {
    let repositoryStandalone =
      isRepositoryTrusted(layers) ? layers.repository.map { [$0.standalone] } ?? [] : []
    let plugins = activePluginPackages(layers).map(\.package).sorted {
      ($0.plugin ?? "").utf8.lexicographicallyPrecedes(($1.plugin ?? "").utf8)
    }
    return ([layers.user.standalone] + repositoryStandalone + plugins).flatMap {
      $0.hooks.compactMap(runtimeHook)
    }
  }

  private static func runtimeHook(
    _ handler: HarnessExtensionHookHandler
  ) -> HarnessExtensionRuntimeHook? {
    guard handler.validity == .valid, let command = handler.command else { return nil }
    return HarnessExtensionRuntimeHook(
      event: handler.event, source: handler.source, plugin: handler.plugin,
      pluginRootPath: handler.pluginRootPath, command: command, args: handler.args)
  }
}

extension HarnessExtensionPluginEntry {
  var hookEntries: [HarnessExtensionHookEntry] {
    (plugin.package?.hooks ?? []).map {
      HarnessExtensionHookEntry(handler: $0, isActive: isActive && $0.validity == .valid)
    }
  }
}

extension HarnessExtensionRuntimeView {
  func hooks(for event: HarnessHookEvent) -> [HarnessExtensionRuntimeHook] {
    hooks.filter { $0.event == event }
  }
}
