import Foundation
import SwiftUI

struct UpdateNotes: Equatable {
  enum Category: Equatable {
    case feature
    case improvement
    case fix
    case neutral

    init(title: String?) {
      switch title?.trimmingCharacters(in: .whitespaces) {
      case "新機能": self = .feature
      case "改善": self = .improvement
      case "修正": self = .fix
      default: self = .neutral
      }
    }
  }

  struct Heading: Equatable {
    let level: Int
    let runs: [MarkdownInlineRun<URL>]

    var plainText: String { runs.plainText }
  }

  struct Section: Equatable {
    let heading: Heading?
    let category: Category
    let blocks: [MarkdownBlock<URL>]

    var title: String? { heading?.plainText }
  }

  let sections: [Section]

  init(markdown: String) {
    let parsed = MarkdownParser.parse(
      markdown, softBreak: .space, resolver: MarkdownWebLinkResolver())
    var built: [(heading: Heading?, blocks: [MarkdownBlock<URL>])] = []
    for block in parsed {
      if case .heading(let level, let runs) = block {
        guard !Self.isBlank(runs) else { continue }
        built.append((heading: Heading(level: level, runs: runs), blocks: []))
        continue
      }
      let normalized = Self.normalizeBlock(block)
      guard !normalized.isEmpty else { continue }
      if built.isEmpty { built.append((heading: nil, blocks: [])) }
      built[built.count - 1].blocks.append(contentsOf: normalized)
    }
    sections = built.map {
      Section(
        heading: $0.heading,
        category: Category(title: $0.heading?.plainText),
        blocks: $0.blocks)
    }
  }

  static func attributed(
    of runs: [MarkdownInlineRun<URL>],
    codeFont: Font = Font.theme.code
  ) -> AttributedString {
    var result = AttributedString()
    for run in runs {
      var part = AttributedString(run.text)
      var intent: InlinePresentationIntent = []
      if run.style.contains(.strong) { intent.insert(.stronglyEmphasized) }
      if run.style.contains(.emphasis) { intent.insert(.emphasized) }
      if !intent.isEmpty { part.inlinePresentationIntent = intent }
      if run.style.contains(.strikethrough) { part.strikethroughStyle = .single }
      if run.style.contains(.code) { part.font = codeFont }
      if let url = run.link {
        part.link = url
        part.foregroundColor = Color.theme.accentPrimary
        part.underlineStyle = .single
      }
      result += part
    }
    return result
  }

  private static func isBlank(_ runs: [MarkdownInlineRun<URL>]) -> Bool {
    runs.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private static func normalizeBlocks(_ blocks: [MarkdownBlock<URL>]) -> [MarkdownBlock<URL>] {
    blocks.flatMap(normalizeBlock)
  }

  private static func normalizeBlock(_ block: MarkdownBlock<URL>) -> [MarkdownBlock<URL>] {
    switch block {
    case .paragraph(let runs):
      return isBlank(runs) ? [] : [.paragraph(runs: runs)]
    case .heading(let level, let runs):
      return isBlank(runs) ? [] : [.heading(level: level, runs: runs)]
    case .blockQuote(let blocks):
      let normalized = normalizeBlocks(blocks)
      return normalized.isEmpty ? [] : [.blockQuote(blocks: normalized)]
    case .list(let list):
      return normalizeList(list)
    case .codeBlock, .table, .thematicBreak:
      return [block]
    }
  }

  private static func normalizeList(_ list: MarkdownList<URL>) -> [MarkdownBlock<URL>] {
    var result: [MarkdownBlock<URL>] = []
    var buffer: [MarkdownListItem<URL>] = []
    var emittedCount = 0

    func flush() {
      guard !buffer.isEmpty else { return }
      let kind: MarkdownListKind =
        switch list.kind {
        case .bullet: .bullet
        case .ordered(let start): .ordered(start: start + emittedCount)
        }
      result.append(.list(MarkdownList(kind: kind, isTight: list.isTight, items: buffer)))
      emittedCount += buffer.count
      buffer.removeAll(keepingCapacity: true)
    }

    for item in list.items {
      let normalizedBlocks = normalizeBlocks(item.blocks)
      guard !normalizedBlocks.isEmpty else { continue }
      let onlyChildLists = normalizedBlocks.allSatisfy {
        if case .list = $0 { return true }
        return false
      }
      if item.task == nil, onlyChildLists {
        for case .list(let childList) in normalizedBlocks {
          if isSameListFamily(childList.kind, list.kind) {
            buffer.append(contentsOf: childList.items)
          } else {
            flush()
            result.append(.list(childList))
          }
        }
      } else {
        buffer.append(MarkdownListItem(task: item.task, blocks: normalizedBlocks))
      }
    }
    flush()
    return result
  }

  private static func isSameListFamily(_ lhs: MarkdownListKind, _ rhs: MarkdownListKind) -> Bool {
    switch (lhs, rhs) {
    case (.bullet, .bullet), (.ordered, .ordered): true
    default: false
    }
  }
}
