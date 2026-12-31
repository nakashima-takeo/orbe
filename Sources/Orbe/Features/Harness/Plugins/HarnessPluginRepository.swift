import Foundation

struct HarnessPluginRepository: Sendable {
  struct Target: Equatable, Sendable {
    let folder: [String]
    let item: HarnessMarketplaceItem?
  }

  struct StagedPackage: Equatable, Sendable {
    let name: String
    let manifestName: String?
  }

  var git: HarnessPluginGit
  let staging: URL
  let folder: URL
  let commit: String
  let tree: HarnessPluginTree

  func marketplace(at subpath: String?) async throws -> HarnessMarketplace? {
    let requests = HarnessMarketplaceFormat.allCases.map { format in
      (format, "\(commit):\(subpath.map { "\($0)/" } ?? "")\(format.definitionPath)")
    }
    let output = try await git.run(
      ["cat-file", "--batch", "--follow-symlinks"], in: folder,
      stdin: Data(requests.map { "\($0.1)\n" }.joined().utf8), usesNetwork: true)
    var definitions: [HarnessMarketplaceFormat: Data] = [:]
    var rest = output[...]
    for (format, request) in requests {
      guard let lineEnd = rest.firstIndex(of: UInt8(ascii: "\n")) else { break }
      let header = GitRunner.lossyUTF8(Data(rest[..<lineEnd]))
      rest = rest[rest.index(after: lineEnd)...]
      guard header != "\(request) missing" else { continue }
      let fields = header.split(separator: " ")
      guard let size = fields.last.flatMap({ Int($0) }), size < rest.count else { break }
      let contentEnd = rest.index(rest.startIndex, offsetBy: size)
      if fields.count == 3, fields[1] == "blob" {
        definitions[format] = Data(rest[..<contentEnd])
      }
      rest = rest[rest.index(after: contentEnd)...]
    }
    return try HarnessMarketplace.parse(definitions, at: subpath)
  }

  func contains(_ entry: HarnessMarketplace.Entry) -> Bool {
    guard case .folder(let folder) = entry.placement else { return false }
    return tree.contains(folder: folder)
  }

  func hasPluginManifest(at subpath: String?) -> Bool {
    HarnessPluginFormat.allCases.contains { format in
      tree.contains(file: "\(subpath.map { "\($0)/" } ?? "")\(format.manifestPath)")
    }
  }

  func fetchContents(of targets: [Target]) async throws {
    try await git.fetchObjects(tree.objectsToCheckOut(targets.map(\.folder)), in: folder)
  }

  func stage(_ target: Target, number: Int) async throws -> StagedPackage {
    guard tree.contains(folder: target.folder) else { throw HarnessPluginError.noPlugin }
    let checkout = "tree-\(number)"
    let package = "package-\(number)"
    let checkoutFolder = staging.appendingPathComponent(checkout, isDirectory: true)
    try await git.run(
      ["worktree", "add", "--quiet", "--detach", "--no-checkout", "../\(checkout)", commit],
      in: folder)
    if !target.folder.isEmpty {
      try await git.run(
        ["sparse-checkout", "set", "--cone", "--skip-checks", "--stdin"], in: checkoutFolder,
        stdin: Data("\(Self.quoted(target.folder.joined(separator: "/")))\n".utf8))
    }
    try await git.run(["checkout", "--progress", "--detach", commit], in: checkoutFolder)
    try HarnessPluginPackageStore.assemble(
      package, from: checkout, in: staging.lastPathComponent, target: target,
      links: tree.links(in: target.folder))
    let plugin = try HarnessPluginVerification.verify(
      HarnessPluginPackage.location(
        id: package, folder: staging.appendingPathComponent(package, isDirectory: true),
        hasMarketplaceItem: target.item != nil))
    return StagedPackage(name: package, manifestName: plugin.manifest?.name)
  }

  private static func quoted(_ path: String) -> String {
    path.hasPrefix("\"") ? "\"\(path.replacingLiteral("\"", with: "\\\""))\"" : path
  }
}

enum HarnessPluginVerification {
  @discardableResult
  static func verify(_ location: HarnessRegisteredPluginLocation) throws -> HarnessExtensionPlugin {
    var budget = HarnessExtensionPackageReader.LayerBudget()
    let load = HarnessExtensionCatalogLoader.loadRegisteredPlugins(
      [location], layerPath: location.folder, budget: &budget)
    guard let plugin = load.plugins.first else { throw HarnessPluginError.noPlugin }
    guard plugin.validity == .valid, let package = plugin.package else {
      let cause = plugin.diagnostics.first { $0.severity == .error } ?? plugin.diagnostics.first
      throw HarnessPluginError.invalidPlugin(cause?.message ?? "")
    }
    let isEmpty =
      package.skills.isEmpty && package.agents.isEmpty && package.mcpServers.isEmpty
      && package.hooks.isEmpty
    guard plugin.manifest != nil || !isEmpty else { throw HarnessPluginError.noPlugin }
    return plugin
  }
}
