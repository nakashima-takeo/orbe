import Foundation

extension HarnessModelPopoverRows {
  struct Query: Equatable {
    let scopedKind: HarnessAgentKind?
    let term: String
    let rawTerm: String

    init(_ text: String) {
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if let space = trimmed.firstIndex(of: " "),
        let kind = HarnessAgentKind(rawValue: trimmed[..<space].lowercased())
      {
        let rest = trimmed[space...].trimmingCharacters(in: .whitespaces)
        scopedKind = kind
        rawTerm = rest
      } else {
        scopedKind = nil
        rawTerm = trimmed
      }
      term = rawTerm.lowercased()
    }

    var isEmpty: Bool { scopedKind == nil && term.isEmpty }

    func namesKind(_ kind: HarnessAgentKind) -> Bool {
      scopedKind == nil && !term.isEmpty && kind.rawValue.hasPrefix(term)
    }

    func admits(_ kind: HarnessAgentKind) -> Bool {
      scopedKind == nil || scopedKind == kind
    }

    func listsWholeSection(_ kind: HarnessAgentKind) -> Bool {
      isEmpty || namesKind(kind) || (scopedKind == kind && term.isEmpty)
    }

    func filterOptions(
      _ options: [HarnessModelCatalogOption],
      kind: HarnessAgentKind
    ) -> [HarnessModelCatalogOption] {
      if listsWholeSection(kind) { return options }
      var prefixHits: [HarnessModelCatalogOption] = []
      var partialHits: [HarnessModelCatalogOption] = []
      for option in options {
        let display =
          HarnessModelPairParts.displayModelName(kind: kind, model: option.value, limit: 120)
          ?? option.displayValue
        let targets = [
          option.value.lowercased(), display.lowercased(), option.displayName.lowercased(),
        ]
        guard targets.contains(where: { $0.contains(term) }) else { continue }
        if targets.contains(where: { $0.hasPrefix(term) }) {
          prefixHits.append(option)
        } else {
          partialHits.append(option)
        }
      }
      return prefixHits + partialHits
    }

    func matchesModel(_ modelId: String, kind: HarnessAgentKind) -> Bool {
      if listsWholeSection(kind) { return true }
      if modelId.lowercased().contains(term) { return true }
      return HarnessModelPairParts.displayModelName(kind: kind, model: modelId, limit: 120)?
        .lowercased().contains(term) == true
    }
  }
}
