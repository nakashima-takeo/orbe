import Foundation

enum HarnessAgentDocumentParser {
  struct Outcome: Equatable, Sendable {
    let localName: String
    let collisionKey: String?
    let description: String?
    let instructions: String?
    let diagnostics: [HarnessExtensionDiagnostic]
  }

  static func parse(data: Data, fallbackLocalName: String) -> Outcome {
    let document: HarnessFrontmatterDocumentParser.Document
    do {
      document = try HarnessFrontmatterDocumentParser.parse(
        data: data, capturedKeys: ["name", "description"])
    } catch {
      return Outcome(
        localName: fallbackLocalName, collisionKey: nil, description: nil,
        instructions: nil, diagnostics: [error])
    }

    var diagnostics: [HarnessExtensionDiagnostic] = []
    let (localName, collisionKey) = resolveName(
      document.fields["name"], fallback: fallbackLocalName, diagnostics: &diagnostics)
    let description = HarnessFrontmatterDocumentParser.validateDescription(
      document.fields["description"], diagnostics: &diagnostics)
    let valid = description != nil && !diagnostics.contains { $0.severity == .error }
    return Outcome(
      localName: localName,
      collisionKey: collisionKey,
      description: valid ? description : nil,
      instructions: valid && !document.body.isEmpty ? document.body : nil,
      diagnostics: diagnostics)
  }

  private static func resolveName(
    _ field: HarnessFrontmatterDocumentParser.Field?, fallback: String,
    diagnostics: inout [HarnessExtensionDiagnostic]
  ) -> (localName: String, collisionKey: String?) {
    let name: String
    if let field {
      guard case .string(let raw) = field.value else {
        diagnostics.append(
          .error(.typeMismatch(key: "name"), "キー「name」は文字列である必要があります。", line: field.line))
        return (fallback, nil)
      }
      guard !HarnessIdentifier.containsForbiddenScalarCharacter(raw) else {
        diagnostics.append(
          .error(.forbiddenCharacter, "キー「name」に禁止された制御文字が含まれています。", line: field.line))
        return (fallback, nil)
      }
      guard !HarnessInstructionText.trimUnicodeWhitespace(raw).isEmpty else {
        diagnostics.append(.error(.emptyValue(key: "name"), "キー「name」は空にできません。", line: field.line))
        return (fallback, nil)
      }
      name = raw
    } else {
      name = fallback
    }
    guard HarnessIdentifier.isValidSegment(name) else {
      let label = HarnessExtensionDiagnostic.safeLabel(name)
      diagnostics.append(
        .error(.invalidAgentName(name), "エージェント名「\(label)」が規約に違反しています。", line: field?.line))
      return (name, nil)
    }
    return (name, name)
  }
}
