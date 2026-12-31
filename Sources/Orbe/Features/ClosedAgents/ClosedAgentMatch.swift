import Foundation

struct ClosedAgentMatch: Equatable {
  static let leadingContexts = [10, 5, 0]

  let query: String

  init?(_ input: String) {
    query = input.trimmingCharacters(in: .whitespaces)
    if query.isEmpty { return nil }
  }

  func matches(_ text: String) -> Bool { firstRange(in: text) != nil }

  func firstRange(in text: String) -> Range<String.Index>? {
    range(in: text, from: text.startIndex)
  }

  func ranges(in text: String) -> [Range<String.Index>] {
    var found: [Range<String.Index>] = []
    while let next = range(in: text, from: found.last?.upperBound ?? text.startIndex) {
      found.append(next)
    }
    return found
  }

  func excerpt(of text: String, leadingContext: Int = leadingContexts[0]) -> String {
    guard let match = firstRange(in: text),
      let start = text.index(
        match.lowerBound, offsetBy: -leadingContext, limitedBy: text.startIndex),
      start > text.startIndex
    else { return text }
    return "…" + text[start...]
  }

  private func range(in text: String, from start: String.Index) -> Range<String.Index>? {
    text.range(
      of: query, options: .caseInsensitive, range: start..<text.endIndex, locale: .current)
  }
}

struct ClosedAgentRow: Equatable {
  let item: ClosedAgentItem
  let message: String?

  static func rows(_ items: [ClosedAgentItem], matching match: ClosedAgentMatch?) -> [Self] {
    items.compactMap { item in
      let first = item.sentMessages?.first.text
      let message = first == item.heading ? nil : first
      let shown = [item.cliName, item.heading, item.folderName, message].compactMap(\.self)
      guard let match, !shown.contains(where: match.matches) else {
        return Self(item: item, message: message)
      }
      return item.sentMessages?.all.last { match.matches($0.text) }
        .map { Self(item: item, message: $0.text) }
    }
  }
}
