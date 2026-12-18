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
  }
}
