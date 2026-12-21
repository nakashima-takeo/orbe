import Foundation

/// フックの 2 層合成。単発は上書きせずユーザー層と信頼済みリポジトリ層を合算し、プラグインは実行対象のプラグイン
/// （同名プラグインの丸ごと置換と無効化を反映したもの）に従う。
extension HarnessExtensionCatalogResolver {
  /// 単発は層ごとに独立して実行するため、片方の層の `hooks.json` が壊れていても他方の層のハンドラは動く。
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
  /// 同梱 `hooks.json` のハンドラ。実行有効性はプラグインのものを引き継ぐ。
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
