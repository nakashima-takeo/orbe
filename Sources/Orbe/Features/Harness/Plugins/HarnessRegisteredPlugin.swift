import Foundation

struct HarnessRegisteredPluginLocation: Equatable, Sendable {
  let id: String
  let folder: String
  var marketplaceItemFile: String?
}

struct HarnessRegisteredPlugin: Equatable, Sendable {
  enum Source: Equatable, Sendable {
    case local(path: String)
    case gitHub(GitHub)
  }

  struct GitHub: Equatable, Sendable {
    let remote: HarnessPluginRemote
    let ref: HarnessPluginRef?
    let subpath: String?
    let marketplacePlugin: String?
    var commit: String
    var autoUpdate: Bool
  }

  let id: String
  var source: Source
  var registeredAt: Date
  var updatedAt: Date

  var location: HarnessRegisteredPluginLocation? {
    switch source {
    case .local(let path):
      return HarnessRegisteredPluginLocation(id: id, folder: path)
    case .gitHub(let gitHub):
      guard let package = HarnessPluginPackage(id: id, commit: gitHub.commit) else { return nil }
      return HarnessRegisteredPluginLocation(
        id: id, folder: package.pluginFolder.path,
        marketplaceItemFile: gitHub.marketplacePlugin == nil
          ? nil : package.marketplaceItemFile.path)
    }
  }

  var gitHub: GitHub? {
    if case .gitHub(let gitHub) = source { return gitHub }
    return nil
  }

  static func isValidLocalPath(_ path: String) -> Bool {
    path.utf8.first == UInt8(ascii: "/") && !path.utf8.contains(0)
  }

  static func isValidSubpath(_ path: String) -> Bool {
    guard !HarnessIdentifier.containsForbiddenScalarCharacter(path),
      !path.unicodeScalars.contains(where: { "\n\t\\".unicodeScalars.contains($0) })
    else { return false }
    return path.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
      !$0.isEmpty && !$0.elementsEqual(".".unicodeScalars) && !$0.elementsEqual("..".unicodeScalars)
        && String($0).lowercased() != ".git"
    }
  }

  static func isValidMarketplacePluginName(_ name: String) -> Bool {
    !name.isEmpty && !HarnessIdentifier.containsForbiddenScalarCharacter(name)
      && !name.unicodeScalars.contains("\n")
  }
}
