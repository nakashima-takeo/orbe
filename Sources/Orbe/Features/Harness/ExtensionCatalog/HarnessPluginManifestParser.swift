import Foundation

/// `plugin.json`（agent-plugins.org v1.1）パーサ。既知 13 項目を型検証し、未知キーは警告で受理する。
/// エラーが 1 件でもあれば `manifest` を `nil` とし、プラグイン全体を不正として扱う。
enum HarnessPluginManifestParser {
  struct Outcome: Equatable, Sendable {
    let manifest: HarnessPluginManifest?
    let diagnostics: [HarnessExtensionDiagnostic]
  }

  static let fileName = "plugin.json"
  static let maxKeywords = 128

  static func parse(data: Data, directoryName: String) -> Outcome {
    let object: [String: HarnessJSONValue]
    switch HarnessExtensionJSONDocument.parseObject(data, fileName: fileName) {
    case .failure(let diagnostic):
      return Outcome(manifest: nil, diagnostics: [diagnostic])
    case .success(let parsed):
      object = parsed
    }
    var manifest = HarnessPluginManifest()
    var diagnostics: [HarnessExtensionDiagnostic] = []
    for key in HarnessExtensionJSONDocument.sortedKeys(object) {
      guard let value = object[key] else { continue }
      for diagnostic in apply(key: key, value: value, directoryName: directoryName, to: &manifest) {
        HarnessExtensionDiagnostic.appendBounded(diagnostic, into: &diagnostics)
      }
    }
    let hasError = diagnostics.contains { $0.severity == .error }
    return Outcome(manifest: hasError ? nil : manifest, diagnostics: diagnostics)
  }

  private static func apply(
    key: String, value: HarnessJSONValue, directoryName: String,
    to manifest: inout HarnessPluginManifest
  ) -> [HarnessExtensionDiagnostic] {
    if let keyPath = textKeyPath(for: key) {
      return assign(HarnessExtensionJSONDocument.nonEmptyText(value, key: key)) {
        manifest[keyPath: keyPath] = $0
      }
    }
    switch key {
    case "$schema":
      return assign(HarnessExtensionJSONDocument.plainText(value, key: key)) {
        manifest.schema = $0
      }
    case "name":
      return applyName(value, directoryName: directoryName, to: &manifest)
    case "author":
      return applyAuthor(value, to: &manifest)
    case "keywords":
      return applyKeywords(value, to: &manifest)
    case "extensions":
      guard value.objectValue != nil else {
        return [.error(.typeMismatch(key: key), "キー「extensions」はオブジェクトである必要があります。")]
      }
      return []
    default:
      let label = HarnessExtensionDiagnostic.safeLabel(key)
      return [.warning(.unknownKey(key), "未定義のキー「\(label)」を無視しました。")]
    }
  }

  private static func textKeyPath(for key: String) -> WritableKeyPath<
    HarnessPluginManifest, String?
  >? {
    switch key {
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
      return [diagnostic]
    }
  }

  private static func applyName(
    _ value: HarnessJSONValue, directoryName: String, to manifest: inout HarnessPluginManifest
  ) -> [HarnessExtensionDiagnostic] {
    guard let name = value.stringValue else {
      return [.error(.typeMismatch(key: "name"), "キー「name」は文字列である必要があります。")]
    }
    guard name.utf8.elementsEqual(directoryName.utf8) else {
      let expected = HarnessExtensionDiagnostic.safeLabel(directoryName)
      let actual = HarnessExtensionDiagnostic.safeLabel(name)
      return [
        .error(
          .pluginNameMismatch(expected: directoryName, actual: name),
          "プラグイン名「\(actual)」がディレクトリ名「\(expected)」と一致しません。")
      ]
    }
    manifest.name = name
    return []
  }

  private static func applyAuthor(
    _ value: HarnessJSONValue, to manifest: inout HarnessPluginManifest
  ) -> [HarnessExtensionDiagnostic] {
    guard let object = value.objectValue else {
      return [.error(.typeMismatch(key: "author"), "キー「author」はオブジェクトである必要があります。")]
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
        diagnostics.append(.warning(.unknownKey("author.\(key)"), "未定義のキー「\(label)」を無視しました。"))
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
      return [.error(.typeMismatch(key: "keywords"), "キー「keywords」は文字列配列である必要があります。")]
    }
    guard items.count <= maxKeywords else {
      return [
        .error(.tooManyItems(key: "keywords"), "キー「keywords」の要素数が上限（128 件）を超えています。")
      ]
    }
    var keywords: [String] = []
    for item in items {
      switch HarnessExtensionJSONDocument.nonEmptyText(item, key: "keywords") {
      case .success(let keyword):
        keywords.append(keyword)
      case .failure(let diagnostic):
        return [diagnostic]
      }
    }
    manifest.keywords = keywords
    return []
  }
}
