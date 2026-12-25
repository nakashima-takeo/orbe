import Foundation
import OrbeEditorCore

@MainActor
enum AppSyntaxRegistry {
  private static var cachedRoot: URL?
  private static var cachedRegistry: LanguageRegistry?

  static func current() -> LanguageRegistry {
    let root = BundledResources.root
    if let cached = cachedRegistry, cachedRoot == root {
      return cached
    }
    let registry = LanguageRegistry(queriesRoot: root)
    cachedRoot = root
    cachedRegistry = registry
    return registry
  }
}
