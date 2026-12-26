import Foundation
import OrbeEditorCore
import cmark_gfm
import cmark_gfm_extensions

struct MarkdownInlineStyle: OptionSet, Sendable, Equatable {
  let rawValue: UInt8

  static let strong = Self(rawValue: 1 << 0)
  static let emphasis = Self(rawValue: 1 << 1)
  static let strikethrough = Self(rawValue: 1 << 2)
  static let code = Self(rawValue: 1 << 3)
}

protocol MarkdownInlineTextRun {
  var text: String { get }
}

struct MarkdownInlineRun<Link: Sendable & Equatable>: Sendable, Equatable, MarkdownInlineTextRun {
  let text: String
  let style: MarkdownInlineStyle
  let link: Link?

  init(_ text: String, style: MarkdownInlineStyle = [], link: Link? = nil) {
    self.text = text
    self.style = style
    self.link = link
  }
}

extension Sequence where Element: MarkdownInlineTextRun {
  var plainText: String {
    map(\.text).joined()
  }
}

enum MarkdownTableAlignment: Sendable, Equatable {
  case leading
  case center
  case trailing
}

struct MarkdownTable<Link: Sendable & Equatable>: Sendable, Equatable {
  let alignments: [MarkdownTableAlignment]
  let headers: [[MarkdownInlineRun<Link>]]
  let rows: [[[MarkdownInlineRun<Link>]]]

  var columnCount: Int { alignments.count }
}

enum MarkdownListKind: Sendable, Equatable {
  case bullet
  case ordered(start: Int)
}

enum MarkdownTaskState: Sendable, Equatable {
  case unchecked
  case checked
}

struct MarkdownListItem<Link: Sendable & Equatable>: Sendable, Equatable {
  let task: MarkdownTaskState?
  let blocks: [MarkdownBlock<Link>]

  var plainText: String {
    blocks.map(\.plainText).joined(separator: "\n")
  }
}

struct MarkdownList<Link: Sendable & Equatable>: Sendable, Equatable {
  let kind: MarkdownListKind
  let isTight: Bool
  let items: [MarkdownListItem<Link>]
}

indirect enum MarkdownBlock<Link: Sendable & Equatable>: Sendable, Equatable {
  case heading(level: Int, runs: [MarkdownInlineRun<Link>])
  case paragraph(runs: [MarkdownInlineRun<Link>])
  case codeBlock(language: String?, code: String)
  case table(MarkdownTable<Link>)
  case list(MarkdownList<Link>)
  case blockQuote(blocks: [MarkdownBlock<Link>])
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

enum MarkdownSoftBreak: Sendable, Equatable {
  case space
  case newline
}

protocol MarkdownLinkResolver {
  associatedtype Link: Sendable & Equatable
  var bareURLSchemes: LinkDetector.Schemes { get }
  mutating func beginInlineContainer()
  mutating func resolveDestination(_ raw: String) -> Link?
  mutating func resolveBareURL(_ raw: String) -> Link?
  mutating func resolveInlineCode(_ code: String) -> Link?
  mutating func detectLinks(
    in text: String, continuesBefore: Bool, continuesAfter: Bool
  ) -> [(range: Range<String.Index>, link: Link)]
}

extension MarkdownLinkResolver {
  var bareURLSchemes: LinkDetector.Schemes { [] }
  mutating func beginInlineContainer() {}
  mutating func resolveBareURL(_ raw: String) -> Link? { nil }
  mutating func resolveInlineCode(_ code: String) -> Link? { nil }
  mutating func detectLinks(
    in text: String, continuesBefore: Bool, continuesAfter: Bool
  ) -> [(range: Range<String.Index>, link: Link)] { [] }
}

enum MarkdownParser {
  typealias Node = MarkdownFootnotes.Node

  static let maxDepth = 8
  static let maxTableColumns = 32
  static let maxTableCells = 1_000

  private static let extensionNames = ["table", "strikethrough", "tasklist"]

  static func parse<Resolver: MarkdownLinkResolver>(
    _ source: String,
    softBreak: MarkdownSoftBreak,
    resolver: Resolver
  ) -> [MarkdownBlock<Resolver.Link>] {
    guard !source.isEmpty else { return [] }
    let normalized =
      source
      .replacingLiteral("\r\n", with: "\n")
      .replacingLiteral("\r", with: "\n")
    cmark_gfm_core_extensions_ensure_registered()
    guard
      let document = parseWithFootnoteProtection(
        normalized, bareURLSchemes: resolver.bareURLSchemes)
    else { return [] }
    defer { cmark_node_free(document) }
    var converter = Converter(source: normalized, softBreak: softBreak, resolver: resolver)
    converter.walk(document)
    return converter.blocks
  }

  private static func parseWithFootnoteProtection(
    _ source: String, bareURLSchemes: LinkDetector.Schemes
  ) -> Node? {
    if source.utf8.contains("[^".utf8) {
      guard
        let first = parseDocument(
          source, options: CMARK_OPT_DEFAULT | CMARK_OPT_SOURCEPOS,
          bareURLSchemes: bareURLSchemes)
      else { return nil }
      if let escaped = MarkdownFootnotes.escapeDefinitions(in: source, document: first) {
        cmark_node_free(first)
        return parseDocument(
          escaped, options: CMARK_OPT_DEFAULT, bareURLSchemes: bareURLSchemes)
      }
      return first
    }
    return parseDocument(source, options: CMARK_OPT_DEFAULT, bareURLSchemes: bareURLSchemes)
  }

  private static func parseDocument(
    _ source: String, options: Int32, bareURLSchemes: LinkDetector.Schemes
  ) -> Node? {
    MarkdownBareURL.withSyntaxExtension(for: bareURLSchemes) { bareURL in
      guard let parser = cmark_parser_new(options) else { return nil }
      defer { cmark_parser_free(parser) }
      for name in extensionNames {
        if let syntax = cmark_find_syntax_extension(name) {
          cmark_parser_attach_syntax_extension(parser, syntax)
        }
      }
      if let bareURL {
        cmark_parser_attach_syntax_extension(parser, bareURL)
      }
      source.utf8CString.withUnsafeBufferPointer { buffer in
        cmark_parser_feed(parser, buffer.baseAddress, buffer.count - 1)
      }
      return cmark_parser_finish(parser)
    }
  }

  static func string(_ pointer: UnsafePointer<CChar>?) -> String {
    pointer.map { String(cString: $0) } ?? ""
  }
}
