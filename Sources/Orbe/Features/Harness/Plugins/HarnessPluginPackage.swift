import Foundation

struct HarnessPluginPackage: Hashable, Sendable {
  static let pluginFolderName = "plugin"
  static let marketplaceItemFileName = "marketplace-item.json"

  static var root: URL? {
    StateDir.base()?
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

  var pluginFolder: URL {
    folder.appendingPathComponent(Self.pluginFolderName, isDirectory: true)
  }

  var marketplaceItemFile: URL { folder.appendingPathComponent(Self.marketplaceItemFileName) }
}
