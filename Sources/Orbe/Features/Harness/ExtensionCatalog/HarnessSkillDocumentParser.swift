import Foundation

enum HarnessSkillDocumentParser {
  struct Outcome: Equatable, Sendable {
    let description: String?
    let body: String?
    let diagnostics: [HarnessExtensionDiagnostic]
  }

  static func parse(data: Data, expectedLocalName: String, isPluginScoped: Bool) -> Outcome {
    let document: HarnessFrontmatterDocumentParser.Document
    do {
      document = try HarnessFrontmatterDocumentParser.parse(
        data: data, capturedKeys: ["name", "description"])
    } catch {
      return Outcome(description: nil, body: nil, diagnostics: [error])
    }
    let fields = document.fields
    var diagnostics: [HarnessExtensionDiagnostic] = []
    validateName(
      fields["name"], expected: expectedLocalName, isPluginScoped: isPluginScoped,
      diagnostics: &diagnostics)
    let description = HarnessFrontmatterDocumentParser.validateDescription(
      fields["description"], diagnostics: &diagnostics)
    guard let description, !diagnostics.contains(where: { $0.severity == .error }) else {
      return Outcome(description: nil, body: nil, diagnostics: diagnostics)
    }
    return Outcome(description: description, body: document.body, diagnostics: diagnostics)
  }

  private static func validateName(
    _ field: HarnessFrontmatterDocumentParser.Field?, expected: String, isPluginScoped: Bool,
    diagnostics: inout [HarnessExtensionDiagnostic]
  ) {
    guard let field else {
      diagnostics.append(.error(.missingRequiredKey("name"), "必須キー「name」がありません。"))
      return
    }
    guard case .string(let name) = field.value else {
      diagnostics.append(
        .error(.typeMismatch(key: "name"), "キー「name」は文字列である必要があります。", line: field.line))
      return
    }
    let label = HarnessExtensionDiagnostic.safeLabel(name)
    if !isPluginScoped, HarnessIdentifier.isReservedStandaloneSkillName(name) {
      diagnostics.append(
        .error(.reservedSkillName(name), "スキル名「\(label)」は予約されているため使用できません。", line: field.line))
    } else if !HarnessIdentifier.isValidSegment(name) {
      diagnostics.append(
        .error(.invalidSkillName(name), "スキル名「\(label)」が規約に違反しています。", line: field.line))
    } else if name != expected {
      let expectedLabel = HarnessExtensionDiagnostic.safeLabel(expected)
      diagnostics.append(
        .error(
          .skillNameMismatch(expected: expected, actual: name),
          "スキル名「\(label)」がディレクトリ名「\(expectedLabel)」と一致しません。", line: field.line))
    }
  }
}
