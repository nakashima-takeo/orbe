import Foundation
import OrbeEditorCore

/// アプリ全体で `BundledResources.root` に追従する単一の `LanguageRegistry` 供給口。
/// エディター面とハーネスストリームで 16 文法のクエリキャッシュを共用する。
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
