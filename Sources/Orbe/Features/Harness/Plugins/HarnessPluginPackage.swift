import Foundation

struct HarnessPluginPackage: Hashable, Sendable {
  static let pluginFolderName = "plugin"
  static let marketplaceItemFileName = "marketplace-item.json"

  nonisolated(unsafe) static var rootOverride: URL?

  static var root: URL? {
    rootOverride
      ?? StateDir.base()?
      .appendingPathComponent("harness", isDirectory: true)
      .appendingPathComponent("plugins", isDirectory: true)
  }

  let id: String
  let commit: String
  let folder: URL

  init?(id: String, commit: String) {
    guard let root = Self.root else { return nil }
    self.id = id
    self.commit = commit
    folder = root.appendingPathComponent(id, isDirectory: true)
      .appendingPathComponent(commit, isDirectory: true)
  }

  static func marketplaceItemFile(in folder: URL) -> URL {
    folder.appendingPathComponent(marketplaceItemFileName)
  }

  static func location(
    id: String, folder: URL, hasMarketplaceItem: Bool
  ) -> HarnessRegisteredPluginLocation {
    HarnessRegisteredPluginLocation(
      id: id, folder: folder.appendingPathComponent(pluginFolderName, isDirectory: true).path,
      marketplaceItemFile: hasMarketplaceItem ? marketplaceItemFile(in: folder).path : nil)
  }
}
