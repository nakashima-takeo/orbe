import Foundation

enum HarnessSkillDocumentParser {
  static func parse(
    data: Data, fallbackLocalName: String, isPluginScoped: Bool
  ) -> HarnessDefinitionDocument {
    HarnessDefinitionDocument.parse(
      data: data, fallbackLocalName: fallbackLocalName,
      restrictions: .init(flags: ["disable-model-invocation"]),
      resolveName: { declared, diagnostics in
        let name = declared?.text ?? fallbackLocalName
        let label = HarnessExtensionDiagnostic.safeLabel(name)
        if !isPluginScoped, HarnessIdentifier.isReservedStandaloneSkillName(name) {
          diagnostics.append(
            .error(
              .reservedSkillName(name), "スキル名「\(label)」は予約されているため使用できません。",
              line: declared?.line))
          return .unresolved(name)
        }
        if HarnessIdentifier.isValidSegment(name) { return .resolved(name) }
        let isFallbackUsable =
          isPluginScoped
          ? HarnessIdentifier.isValidSegment(fallbackLocalName)
          : HarnessIdentifier.isValidStandaloneSkillName(fallbackLocalName)
        guard isFallbackUsable else {
          diagnostics.append(
            .error(
              .invalidSkillName(name), "スキル名「\(label)」が規約に違反しています。", line: declared?.line))
          return .unresolved(name)
        }
        diagnostics.append(
          .note(
            .invalidSkillName(name),
            "スキル名「\(label)」が規約に違反しているため、ディレクトリ名「\(fallbackLocalName)」を使用します。",
            line: declared?.line))
        return .resolved(fallbackLocalName)
      })
  }
}
