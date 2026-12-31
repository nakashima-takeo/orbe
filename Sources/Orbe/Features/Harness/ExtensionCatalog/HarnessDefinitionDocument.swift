import Foundation

struct HarnessDefinitionDocument: Equatable, Sendable {
  struct Name {
    let localName: String
    let isResolved: Bool

    static func resolved(_ localName: String) -> Self {
      Self(localName: localName, isResolved: true)
    }

    static func unresolved(_ localName: String) -> Self {
      Self(localName: localName, isResolved: false)
    }
  }

  struct DeclaredName {
    let text: String
    let line: Int
  }

  struct Restrictions {
    var keys: [String] = []
    var flags: [String] = []
  }

  private static let unavailablePlaceholders = ["${CLAUDE_PLUGIN_DATA}", "${CLAUDE_PROJECT_DIR}"]

  let localName: String
  let collisionKey: String?
  let description: String?
  let body: String?
  let diagnostics: [HarnessExtensionDiagnostic]

  static func invalid(localName: String, _ diagnostic: HarnessExtensionDiagnostic) -> Self {
    Self(
      localName: localName, collisionKey: nil, description: nil, body: nil,
      diagnostics: [diagnostic])
  }

  static func parse(
    data: Data, fallbackLocalName: String, restrictions: Restrictions,
    resolveName: (DeclaredName?, inout [HarnessExtensionDiagnostic]) -> Name
  ) -> Self {
    let document: HarnessFrontmatterDocumentParser.Document
    do {
      document = try HarnessFrontmatterDocumentParser.parse(
        data: data, capturedKeys: ["name", "description"],
        optionalKeys: Set(restrictions.keys + restrictions.flags))
    } catch {
      return invalid(localName: fallbackLocalName, error)
    }
    var diagnostics: [HarnessExtensionDiagnostic] = []
    let name: Name
    switch declaredName(document.fields["name"]) {
    case .success(let declared):
      name = resolveName(declared, &diagnostics)
    case .failure(let diagnostic):
      diagnostics.append(diagnostic)
      name = .unresolved(fallbackLocalName)
    }
    let description = validateDescription(
      document.fields["description"], diagnostics: &diagnostics)
    let isValid = !diagnostics.contains { $0.severity == .error }
    return Self(
      localName: name.localName, collisionKey: name.isResolved ? name.localName : nil,
      description: isValid ? description : nil, body: isValid ? document.body : nil,
      diagnostics: diagnostics + restrictionNotes(restrictions, in: document)
        + unavailablePlaceholderNotes(document.body))
  }

  private static func declaredName(
    _ field: HarnessFrontmatterDocumentParser.Field?
  ) -> Result<DeclaredName?, HarnessExtensionDiagnostic> {
    guard let field else { return .success(nil) }
    guard case .string(let text) = field.value else {
      return .failure(
        .error(.typeMismatch(key: "name"), "キー「name」は文字列である必要があります。", line: field.line))
    }
    guard !HarnessIdentifier.containsForbiddenScalarCharacter(text) else {
      return .failure(
        .error(.forbiddenCharacter, "キー「name」に禁止された制御文字が含まれています。", line: field.line))
    }
    guard !HarnessInstructionText.trimUnicodeWhitespace(text).isEmpty else {
      return .failure(
        .error(.emptyValue(key: "name"), "キー「name」は空にできません。", line: field.line))
    }
    return .success(DeclaredName(text: text, line: field.line))
  }

  private static func validateDescription(
    _ field: HarnessFrontmatterDocumentParser.Field?,
    diagnostics: inout [HarnessExtensionDiagnostic]
  ) -> String? {
    guard let field else {
      diagnostics.append(.error(.missingRequiredKey("description"), "必須キー「description」がありません。"))
      return nil
    }
    guard case .string(let raw) = field.value else {
      diagnostics.append(
        .error(
          .typeMismatch(key: "description"), "キー「description」は文字列である必要があります。",
          line: field.line))
      return nil
    }
    guard !HarnessIdentifier.containsForbiddenScalarCharacter(raw) else {
      diagnostics.append(
        .error(.forbiddenCharacter, "キー「description」に禁止された制御文字が含まれています。", line: field.line))
      return nil
    }
    let trimmed = HarnessInstructionText.trimUnicodeWhitespace(raw)
    guard !trimmed.isEmpty else {
      diagnostics.append(
        .error(.emptyValue(key: "description"), "キー「description」は空にできません。", line: field.line))
      return nil
    }
    return trimmed
  }

  private static func restrictionNotes(
    _ restrictions: Restrictions, in document: HarnessFrontmatterDocumentParser.Document
  ) -> [HarnessExtensionDiagnostic] {
    let keys =
      restrictions.keys.filter {
        document.keys.contains($0) && document.fields[$0]?.value != .null
      } + restrictions.flags.filter { document.fields[$0]?.value == .bool(true) }
    guard !keys.isEmpty else { return [] }
    let labels = keys.map { "「\($0)」" }.joined()
    return [.note(.unenforcedRestriction(keys), "キー\(labels)による制限は適用しません。")]
  }

  private static func unavailablePlaceholderNotes(_ body: String) -> [HarnessExtensionDiagnostic] {
    unavailablePlaceholders.filter { body.range(of: $0, options: .literal) != nil }.map {
      .note(.unsupportedPlaceholder($0), "本文の \($0) には対応していません。")
    }
  }
}
