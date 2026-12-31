import Foundation

struct HarnessMarketplace: Equatable, Sendable {
  struct Entry: Equatable, Sendable {
    let name: String
    let item: HarnessMarketplaceItem
    let placement: Placement

    var description: String? { item.outcome.manifest?.description }

    var isInRepository: Bool {
      if case .folder = placement { return true }
      return false
    }
  }

  enum Placement: Equatable, Sendable {
    case folder([String])
    case otherSource(String)
    case unresolvable
  }

  static let maxDefinitionBytes = 8 * 1_048_576

  let entries: [Entry]

  func entry(named name: String) -> Entry? {
    entries.first { $0.name.utf8.elementsEqual(name.utf8) }
  }

  static func parse(
    _ definitions: [HarnessMarketplaceFormat: Data], at subpath: String?
  ) throws -> Self? {
    guard !definitions.isEmpty else { return nil }
    var entries: [Entry] = []
    var indices: [[UInt8]: Int] = [:]
    for format in HarnessMarketplaceFormat.allCases {
      guard let data = definitions[format] else { continue }
      for entry in try parse(data, format: format, at: subpath) {
        let name = Array(entry.name.utf8)
        guard let index = indices[name] else {
          indices[name] = entries.count
          entries.append(entry)
          continue
        }
        let existing = entries[index]
        if existing.item.format != format, !existing.isInRepository, entry.isInRepository {
          entries[index] = entry
        }
      }
    }
    return Self(entries: entries)
  }

  private static func parse(
    _ data: Data, format: HarnessMarketplaceFormat, at subpath: String?
  ) throws -> [Entry] {
    guard data.count <= maxDefinitionBytes,
      let definition = HarnessJSONValue.parse(line: data)?.objectValue,
      let plugins = definition["plugins"]?.arrayValue
    else { throw HarnessPluginError.invalidMarketplace(format.definitionPath) }
    let base = subpath?.split(separator: "/").map(String.init) ?? []
    let pluginRoot = definition["metadata"]?.objectValue?["pluginRoot"]?.stringValue
    return plugins.compactMap { plugin in
      guard let fields = plugin.objectValue, let name = fields["name"]?.stringValue,
        HarnessRegisteredPlugin.isValidMarketplacePluginName(name)
      else { return nil }
      return Entry(
        name: name, item: HarnessMarketplaceItem(format: format, fields: fields),
        placement: placement(
          of: fields["source"], format: format, pluginRoot: pluginRoot, base: base))
    }
  }

  private static func placement(
    of source: HarnessJSONValue?, format: HarnessMarketplaceFormat, pluginRoot: String?,
    base: [String]
  ) -> Placement {
    guard let path = source?.stringValue else {
      return source?.objectValue.map { .otherSource(label(ofSource: $0)) } ?? .unresolvable
    }
    if path.contains("://") { return .otherSource(path) }
    let startsAtMarketplace = path == "." || path.hasPrefix("./")
    let root: String?
    switch format {
    case .claude:
      guard startsAtMarketplace || pluginRoot != nil else { return .otherSource(path) }
      root = startsAtMarketplace ? nil : pluginRoot
    case .cursor:
      root = pluginRoot
    }
    guard let rootComponents = HarnessPackageLayout.relativeComponents(root ?? "."),
      let components = HarnessPackageLayout.relativeComponents(path)
    else { return .unresolvable }
    let folder = rootComponents + components
    guard folder.isEmpty || HarnessRegisteredPlugin.isValidSubpath(folder.joined(separator: "/"))
    else { return .unresolvable }
    return .folder(base + folder)
  }

  private static func label(ofSource source: [String: HarnessJSONValue]) -> String {
    let origin = ["repo", "url", "package", "source"].lazy
      .compactMap { source[$0]?.stringValue }.first
    return [origin, source["path"]?.stringValue, source["ref"]?.stringValue]
      .compactMap(\.self).joined(separator: " · ")
  }
}

struct HarnessMarketplaceChoice: Equatable, Sendable {
  enum Obstacle: Equatable, Sendable {
    case otherSource(String)
    case folderMissing
    case registered

    func message(_ language: Language) -> String {
      switch self {
      case .otherSource(let source):
        L10n.format(
          .harnessPluginItemOtherSource, language,
          HarnessTextSanitizer.sanitizeTitle(
            source, limit: HarnessTextSanitizer.maxToolTitleLimit))
      case .folderMissing: L10n.string(.harnessPluginItemFolderMissing, language)
      case .registered: L10n.string(.harnessPluginItemRegistered, language)
      }
    }
  }

  let name: String
  let description: String?
  let obstacle: Obstacle?
}
