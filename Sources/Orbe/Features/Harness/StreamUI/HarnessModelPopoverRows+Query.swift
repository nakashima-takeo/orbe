import Foundation

extension HarnessModelPopoverRows {
  /// 検索語の解釈。`<cli> <語>` は 1 CLI への絞り込み。
  struct Query: Equatable {
    let scopedKind: HarnessAgentKind?
    /// 小文字化した照合語。
    let term: String
    /// 照合語の原文（任意モデル ID の指定に使う）。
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

    /// CLI 名そのもの（前方一致）を検索しているか。
    func namesKind(_ kind: HarnessAgentKind) -> Bool {
      scopedKind == nil && !term.isEmpty && kind.rawValue.hasPrefix(term)
    }

    func admits(_ kind: HarnessAgentKind) -> Bool {
      scopedKind == nil || scopedKind == kind
    }

    func listsWholeSection(_ kind: HarnessAgentKind) -> Bool {
      isEmpty || namesKind(kind) || (scopedKind == kind && term.isEmpty)
    }

    /// 原本 ID・接頭辞除去後の表示名・`displayName` のいずれかで絞り込み、前方一致を先頭へ並べる。
    func filterOptions(
      _ options: [HarnessModelCatalogOption],
      kind: HarnessAgentKind
    ) -> [HarnessModelCatalogOption] {
      if listsWholeSection(kind) { return options }
      let hits = options.filter { option in
        let display =
          HarnessModelPairParts.displayModelName(kind: kind, model: option.value, limit: 120)
          ?? option.displayValue
        return option.value.lowercased().contains(term)
          || display.lowercased().contains(term)
          || option.displayName.lowercased().contains(term)
      }
      let isPrefix: (HarnessModelCatalogOption) -> Bool = { option in
        let display =
          HarnessModelPairParts.displayModelName(kind: kind, model: option.value, limit: 120)
          ?? option.displayValue
        return option.value.lowercased().hasPrefix(term)
          || display.lowercased().hasPrefix(term)
          || option.displayName.lowercased().hasPrefix(term)
      }
      return hits.filter(isPrefix) + hits.filter { !isPrefix($0) }
    }

    func matchesModel(_ modelId: String, kind: HarnessAgentKind) -> Bool {
      if listsWholeSection(kind) { return true }
      if modelId.lowercased().contains(term) { return true }
      return HarnessModelPairParts.displayModelName(kind: kind, model: modelId, limit: 120)?
        .lowercased().contains(term) == true
    }
  }
}
