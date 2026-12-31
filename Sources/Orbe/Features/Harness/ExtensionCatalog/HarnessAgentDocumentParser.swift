import Foundation

enum HarnessAgentDocumentParser {
  static func parse(data: Data, fallbackLocalName: String) -> HarnessDefinitionDocument {
    HarnessDefinitionDocument.parse(
      data: data, fallbackLocalName: fallbackLocalName,
      restrictions: .init(keys: ["tools", "disallowedTools"], flags: ["readonly"]),
      resolveName: { declared, diagnostics in
        let name = declared?.text ?? fallbackLocalName
        if HarnessIdentifier.isValidSegment(name) { return .resolved(name) }
        let label = HarnessExtensionDiagnostic.safeLabel(name)
        diagnostics.append(
          .error(
            .invalidAgentName(name), "エージェント名「\(label)」が規約に違反しています。", line: declared?.line))
        return .unresolved(name)
      })
  }
}
