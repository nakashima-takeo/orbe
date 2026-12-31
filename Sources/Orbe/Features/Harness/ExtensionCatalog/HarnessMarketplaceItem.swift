import Foundation

enum HarnessMarketplaceFormat: String, CaseIterable, Sendable {
  case claude
  case cursor

  var definitionPath: String {
    switch self {
    case .claude: ".claude-plugin/marketplace.json"
    case .cursor: ".cursor-plugin/marketplace.json"
    }
  }

  var pluginFormat: HarnessPluginFormat {
    switch self {
    case .claude: .claude
    case .cursor: .cursor
    }
  }
}

struct HarnessMarketplaceItem: Equatable, Sendable {
  private static let formatKey = "format"
  private static let itemKey = "item"
  private static let placementKeys: Set<String> = ["source", "strict"]
  private static let exclusiveComponents: Set<HarnessUnsupportedComponent> = [
    .commands, .hooks, .outputStyles, .themes,
  ]

  let format: HarnessMarketplaceFormat
  let fields: [String: HarnessJSONValue]
  let outcome: HarnessPluginManifestParser.Outcome

  init(format: HarnessMarketplaceFormat, fields: [String: HarnessJSONValue]) {
    self.format = format
    self.fields = fields
    var outcome = HarnessPluginManifestParser.parse(
      fields.filter { !Self.placementKeys.contains($0.key) }, path: format.definitionPath)
    let isMarketplaceRoot =
      fields["source"]?.stringValue.flatMap(HarnessPackageLayout.relativeComponents) == []
    outcome.declarations.listsEverySkill =
      format == .claude && isMarketplaceRoot && outcome.declarations.skills != nil
    self.outcome = outcome
  }

  static func parse(_ data: Data) -> Result<Self, HarnessExtensionDiagnostic> {
    let fileName = HarnessPluginPackage.marketplaceItemFileName
    return HarnessExtensionJSONDocument.parseObject(data, fileName: fileName).flatMap { object in
      guard
        let format = object[formatKey]?.stringValue.flatMap(HarnessMarketplaceFormat.init),
        let fields = object[itemKey]?.objectValue
      else { return .failure(.error(.invalidSyntax, "\(fileName) の形式が不正です。")) }
      return .success(Self(format: format, fields: fields))
    }
  }

  func encoded() -> Data? {
    HarnessJSONValue.object([
      Self.formatKey: .string(format.rawValue), Self.itemKey: .object(fields),
    ]).encodeNDJSON()
  }

  var isStrict: Bool { fields["strict"]?.boolValue != false }

  var declaresComponents: Bool {
    let declarations = outcome.declarations
    return declarations.skills != nil || declarations.agents != nil || !outcome.hookPaths.isEmpty
      || !outcome.unsupportedComponents.isDisjoint(with: Self.exclusiveComponents)
  }
}
