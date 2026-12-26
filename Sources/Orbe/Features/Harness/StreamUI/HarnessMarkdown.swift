import Foundation
import cmark_gfm
import cmark_gfm_extensions

struct HarnessMarkdownInlineStyle: OptionSet, Sendable, Equatable {
  let rawValue: UInt8

  static let strong = Self(rawValue: 1 << 0)
  static let emphasis = Self(rawValue: 1 << 1)
  static let strikethrough = Self(rawValue: 1 << 2)
  static let code = Self(rawValue: 1 << 3)
}

struct HarnessMarkdownInlineRun: Sendable, Equatable {
  let text: String
  let style: HarnessMarkdownInlineStyle
  let link: HarnessMarkdownLink?
  let linkId: Int?

  init(
    _ text: String,
    style: HarnessMarkdownInlineStyle = [],
    link: HarnessMarkdownLink? = nil,
    linkId: Int? = nil
  ) {
    self.text = text
    self.style = style
    self.link = link
    self.linkId = linkId
  }
}

extension [HarnessMarkdownInlineRun] {
  var plainText: String {
    map(\.text).joined()
  }
}

enum HarnessMarkdownTableAlignment: Sendable, Equatable {
  case leading
  case center
  case trailing
}

struct HarnessMarkdownTable: Sendable, Equatable {
  let alignments: [HarnessMarkdownTableAlignment]
  let headers: [[HarnessMarkdownInlineRun]]
  let rows: [[[HarnessMarkdownInlineRun]]]

  var columnCount: Int { alignments.count }
}

enum HarnessMarkdownListKind: Sendable, Equatable {
  case bullet
  case ordered(start: Int)
}

enum HarnessMarkdownTaskState: Sendable, Equatable {
  case unchecked
  case checked
}

struct HarnessMarkdownListItem: Sendable, Equatable {
  let task: HarnessMarkdownTaskState?
  let blocks: [HarnessMarkdownBlock]

  var plainText: String {
    blocks.map(\.plainText).joined(separator: "\n")
  }
}

struct HarnessMarkdownList: Sendable, Equatable {
  let kind: HarnessMarkdownListKind
  let isTight: Bool
  let items: [HarnessMarkdownListItem]
}

indirect enum HarnessMarkdownBlock: Sendable, Equatable {
  case heading(level: Int, runs: [HarnessMarkdownInlineRun])
  case paragraph(runs: [HarnessMarkdownInlineRun])
  case codeBlock(language: String?, code: String)
  case table(HarnessMarkdownTable)
  case list(HarnessMarkdownList)
  case blockQuote(blocks: [HarnessMarkdownBlock])
  case thematicBreak

  var plainText: String {
    switch self {
    case .heading(_, let runs), .paragraph(let runs):
      return runs.plainText
    case .codeBlock(_, let code):
      return code
    case .table(let table):
      let head = table.headers.map(\.plainText).joined(separator: " | ")
      let body = table.rows.map { $0.map(\.plainText).joined(separator: " | ") }
      return ([head] + body).joined(separator: "\n")
    case .list(let list):
      return list.items.map(\.plainText).joined(separator: "\n")
    case .blockQuote(let blocks):
      return blocks.map(\.plainText).joined(separator: "\n")
    case .thematicBreak:
      return ""
    }
  }
}

enum HarnessMarkdown {
  static let maxDepth = 8
  static let maxTableColumns = 32
  static let maxTableCells = 1_000

  private static let extensionNames = ["table", "strikethrough", "tasklist"]

  static func blocks(_ source: String) -> [HarnessMarkdownBlock] {
    guard !source.isEmpty else { return [] }
    let normalized =
      source
      .replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
      .replacingOccurrences(of: "\r", with: "\n", options: .literal)
    cmark_gfm_core_extensions_ensure_registered()
    guard let document = parseWithFootnoteProtection(normalized) else { return [] }
    defer { cmark_node_free(document) }
    var converter = Converter(source: normalized)
    converter.walk(document)
    return converter.blocks
  }

  private static func parseWithFootnoteProtection(_ source: String) -> Node? {
    if source.utf8.contains("[^".utf8) {
      guard let first = parseDocument(source, options: CMARK_OPT_DEFAULT | CMARK_OPT_SOURCEPOS)
      else { return nil }
      if let escaped = escapeFootnoteDefinitions(in: source, document: first) {
        cmark_node_free(first)
        return parseDocument(escaped, options: CMARK_OPT_DEFAULT)
      }
      return first
    }
    return parseDocument(source, options: CMARK_OPT_DEFAULT)
  }

  private static func parseDocument(_ source: String, options: Int32) -> Node? {
    guard let parser = cmark_parser_new(options) else { return nil }
    defer { cmark_parser_free(parser) }
    for name in extensionNames {
      if let syntax = cmark_find_syntax_extension(name) {
        cmark_parser_attach_syntax_extension(parser, syntax)
      }
    }
    source.utf8CString.withUnsafeBufferPointer { buffer in
      cmark_parser_feed(parser, buffer.baseAddress, buffer.count - 1)
    }
    return cmark_parser_finish(parser)
  }

  static func typeName(_ node: Node) -> String {
    string(cmark_node_get_type_string(node))
  }

  static func literal(_ node: Node) -> String {
    string(cmark_node_get_literal(node))
  }

  static func string(_ pointer: UnsafePointer<CChar>?) -> String {
    pointer.map { String(cString: $0) } ?? ""
  }
}
