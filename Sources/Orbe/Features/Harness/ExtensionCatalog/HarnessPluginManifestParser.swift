import Foundation

enum HarnessPluginManifestParser {
  struct Outcome: Equatable, Sendable {
    let manifest: HarnessPluginManifest?
    var declarations: HarnessPluginDeclarations
    var unsupportedComponents: Set<HarnessUnsupportedComponent> = []
    var hookPaths: [String] = []
    var diagnostics: [HarnessExtensionDiagnostic]
  }

  private struct Contents {
    var manifest = HarnessPluginManifest()
    var declarations: HarnessPluginDeclarations
    var unsupportedComponents: Set<HarnessUnsupportedComponent> = []
    var hookPaths: [String] = []
  }

  static let maxKeywords = 128
  static let maxDeclarations = 512

  private static let ignoredKeys: Set<String> = [
    "extensions", "logo", "icon", "category", "tags", "publisher", "metadata",
    "minClientVersions", "engines", "network", "types", "documentationUrl", "supportUrl",
    "relevance",
  ]

  static func parse(data: Data, path: String) -> Outcome {
    switch HarnessExtensionJSONDocument.parseObject(data, fileName: path) {
    case .failure(let diagnostic):
      Outcome(
        manifest: nil, declarations: HarnessPluginDeclarations(definedIn: path),
        diagnostics: [diagnostic])
    case .success(let object):
      parse(object, path: path)
    }
  }

  static func parse(_ object: [String: HarnessJSONValue], path: String) -> Outcome {
    var contents = Contents(declarations: HarnessPluginDeclarations(definedIn: path))
    var diagnostics: [HarnessExtensionDiagnostic] = []
    for key in HarnessExtensionJSONDocument.sortedKeys(object) {
      guard let value = object[key] else { continue }
      for diagnostic in apply(key: key, value: value, to: &contents) {
        HarnessExtensionDiagnostic.appendBounded(diagnostic, into: &diagnostics)
      }
    }
    return Outcome(
      manifest: contents.manifest, declarations: contents.declarations,
      unsupportedComponents: contents.unsupportedComponents, hookPaths: contents.hookPaths,
      diagnostics: diagnostics)
  }

  private static func apply(
    key: String, value: HarnessJSONValue, to contents: inout Contents
  ) -> [HarnessExtensionDiagnostic] {
    if let keyPath = textKeyPath(for: key) {
      return assign(HarnessExtensionJSONDocument.nonEmptyText(value, key: key)) {
        contents.manifest[keyPath: keyPath] = $0
      }
    }
    if let component = HarnessUnsupportedComponent(manifestKey: key) {
      if component == .hooks { return applyHooks(value, to: &contents) }
      contents.unsupportedComponents.insert(component)
      return []
    }
    switch key {
    case "$schema":
      contents.manifest.schema = value.stringValue
      return []
    case "author":
      return applyAuthor(value, to: &contents.manifest)
    case "keywords":
      return applyKeywords(value, to: &contents.manifest)
    case "skills":
      return declare(
        value, key: key, element: \.stringValue,
        store: { contents.declarations.skills = $0 })
    case "agents":
      return declare(
        value, key: key, element: \.stringValue,
        store: { contents.declarations.agents = $0 })
    case "mcpServers":
      return declare(
        value, key: key, element: mcpServers,
        store: { contents.declarations.mcpServers = $0 })
    case _ where ignoredKeys.contains(key):
      return []
    default:
      let label = HarnessExtensionDiagnostic.safeLabel(key)
      return [.note(.unknownKey(key), "未定義のキー「\(label)」を無視しました。")]
    }
  }

  private static func textKeyPath(for key: String) -> WritableKeyPath<
    HarnessPluginManifest, String?
  >? {
    switch key {
    case "name": \.name
    case "displayName": \.displayName
    case "version": \.version
    case "description": \.description
    case "homepage": \.homepage
    case "repository": \.repository
    case "license": \.license
    case "privacyPolicyUrl": \.privacyPolicyUrl
    case "termsOfServiceUrl": \.termsOfServiceUrl
    default: nil
    }
  }

  private static func assign(
    _ result: Result<String, HarnessExtensionDiagnostic>, _ store: (String) -> Void
  ) -> [HarnessExtensionDiagnostic] {
    switch result {
    case .success(let text):
      store(text)
      return []
    case .failure(let diagnostic):
      return [diagnostic.loweredToWarning()]
    }
  }

  private static func declare<Element>(
    _ value: HarnessJSONValue, key: String, element: (HarnessJSONValue) -> Element?,
    store: ([Element]) -> Void
  ) -> [HarnessExtensionDiagnostic] {
    let (items, diagnostics) = declaredItems(value, key: key)
    let elements = items.compactMap(element)
    if !elements.isEmpty || items.isEmpty { store(elements) }
    guard elements.count < items.count else { return diagnostics }
    return diagnostics + [
      .warning(.typeMismatch(key: key), "キー「\(key)」に対応していない型の値があるため、その値を無視しました。")
    ]
  }

  private static func declaredItems(
    _ value: HarnessJSONValue, key: String
  ) -> (items: ArraySlice<HarnessJSONValue>, diagnostics: [HarnessExtensionDiagnostic]) {
    let items = value.arrayValue ?? [value]
    guard items.count > maxDeclarations else { return (items[...], []) }
    return (
      items.prefix(maxDeclarations),
      [
        .warning(
          .tooManyItems(key: key), "キー「\(key)」の要素数が上限（512 件）を超えたため、先頭 512 件だけを使用します。")
      ]
    )
  }

  private static func mcpServers(
    _ value: HarnessJSONValue
  ) -> HarnessPluginDeclarations.MCPServers? {
    if let servers = value.objectValue { return .inline(servers) }
    return value.stringValue.map { .path($0) }
  }

  private static func applyHooks(
    _ value: HarnessJSONValue, to contents: inout Contents
  ) -> [HarnessExtensionDiagnostic] {
    let (items, diagnostics) = declaredItems(value, key: "hooks")
    contents.hookPaths = items.compactMap(\.stringValue)
    let pointsOnlyToRootFile =
      contents.hookPaths.count == items.count
      && contents.hookPaths.allSatisfy {
        HarnessPackageLayout.relativeComponents($0) == [HarnessHooksManifestParser.fileName]
      }
    if !pointsOnlyToRootFile { contents.unsupportedComponents.insert(.hooks) }
    return diagnostics
  }

  private static func applyAuthor(
    _ value: HarnessJSONValue, to manifest: inout HarnessPluginManifest
  ) -> [HarnessExtensionDiagnostic] {
    guard let object = value.objectValue else {
      return assign(HarnessExtensionJSONDocument.nonEmptyText(value, key: "author")) {
        manifest.author = HarnessPluginManifest.Author(name: $0)
      }
    }
    var author = HarnessPluginManifest.Author()
    var diagnostics: [HarnessExtensionDiagnostic] = []
    for key in HarnessExtensionJSONDocument.sortedKeys(object) {
      guard let field = object[key] else { continue }
      let keyPath: WritableKeyPath<HarnessPluginManifest.Author, String?>
      switch key {
      case "name": keyPath = \.name
      case "email": keyPath = \.email
      case "url": keyPath = \.url
      default:
        let label = HarnessExtensionDiagnostic.safeLabel("author.\(key)")
        diagnostics.append(.note(.unknownKey("author.\(key)"), "未定義のキー「\(label)」を無視しました。"))
        continue
      }
      diagnostics += assign(HarnessExtensionJSONDocument.nonEmptyText(field, key: "author.\(key)"))
      {
        author[keyPath: keyPath] = $0
      }
    }
    manifest.author = author
    return diagnostics
  }

  private static func applyKeywords(
    _ value: HarnessJSONValue, to manifest: inout HarnessPluginManifest
  ) -> [HarnessExtensionDiagnostic] {
    guard let items = value.arrayValue else {
      return [.warning(.typeMismatch(key: "keywords"), "キー「keywords」は文字列配列である必要があります。")]
    }
    guard items.count <= maxKeywords else {
      return [
        .warning(.tooManyItems(key: "keywords"), "キー「keywords」の要素数が上限（128 件）を超えています。")
      ]
    }
    var keywords: [String] = []
    for item in items {
      switch HarnessExtensionJSONDocument.nonEmptyText(item, key: "keywords") {
      case .success(let keyword):
        keywords.append(keyword)
      case .failure(let diagnostic):
        return [diagnostic.loweredToWarning()]
      }
    }
    manifest.keywords = keywords
    return []
  }
}
