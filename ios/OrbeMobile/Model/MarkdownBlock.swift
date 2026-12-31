import Foundation

struct MarkdownBlock: Equatable, Sendable {
  enum Marker: Equatable, Sendable {
    case bullet
    case number(Int)
  }

  enum Kind: Equatable, Sendable {
    case heading(level: Int)
    case paragraph
    case item(Marker?, depth: Int)
    case code
  }

  let kind: Kind
  var text: AttributedString

  static func parse(_ source: String) -> [MarkdownBlock] {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
    guard let document = try? AttributedString(markdown: source, options: options) else {
      return [MarkdownBlock(kind: .paragraph, text: AttributedString(source))]
    }
    var blocks: [MarkdownBlock] = []
    var previous: Group?
    var startedItems: Set<Int> = []
    for run in document.runs {
      let components = run.presentationIntent?.components ?? []
      let group = Group(components)
      var piece = AttributedString(document[run.range])
      piece.presentationIntent = nil
      piece.link = nil
      if let previous, group.block == previous.block {
        if group.cell != previous.cell { blocks[blocks.count - 1].text += "  " }
        blocks[blocks.count - 1].text += piece
      } else {
        let startsItem = group.item.map { startedItems.insert($0).inserted } ?? false
        blocks.append(
          MarkdownBlock(kind: Kind(components, startsItem: startsItem), text: piece))
      }
      previous = group
    }
    return blocks.map(\.trimmed)
  }

  private struct Group {
    var block: Int?
    var cell: Int?
    var item: Int?

    init(_ components: [PresentationIntent.IntentType]) {
      block = components.first?.identity
      for component in components {
        switch component.kind {
        case .tableCell: cell = component.identity
        case .tableRow, .tableHeaderRow: block = component.identity
        case .listItem: item = item ?? component.identity
        default: break
        }
      }
    }
  }

  private var trimmed: MarkdownBlock {
    var text = text.joiningSoftBreaks()
    while text.characters.last?.isNewline == true { text.characters.removeLast() }
    return MarkdownBlock(kind: kind, text: text)
  }
}

extension MarkdownBlock.Kind {
  fileprivate init(_ components: [PresentationIntent.IntentType], startsItem: Bool) {
    var marker: MarkdownBlock.Marker?
    var depth = 0
    for (component, parent) in zip(components, components.dropFirst()) {
      guard case .listItem(let ordinal) = component.kind else { continue }
      depth += 1
      if depth == 1 { marker = parent.kind == .orderedList ? .number(ordinal) : .bullet }
    }
    switch components.first?.kind {
    case .header(let level): self = .heading(level: level)
    case .codeBlock: self = .code
    default: self = depth == 0 ? .paragraph : .item(startsItem ? marker : nil, depth: depth)
    }
  }
}

extension AttributedString {
  fileprivate func joiningSoftBreaks() -> AttributedString {
    var joined = AttributedString()
    for run in runs {
      if run.inlinePresentationIntent?.contains(.softBreak) == true,
        let before = joined.unicodeScalars.last,
        let after = self[run.range.upperBound...].unicodeScalars.first,
        before.isFullWidth, after.isFullWidth
      {
        continue
      }
      joined += self[run.range]
    }
    return joined
  }
}

extension Unicode.Scalar {
  fileprivate var isFullWidth: Bool {
    switch value {
    case 0x2E80...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFF01...0xFF60, 0x20000...0x3FFFF:
      true
    default: false
    }
  }
}
