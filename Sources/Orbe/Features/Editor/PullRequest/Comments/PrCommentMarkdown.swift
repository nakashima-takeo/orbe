import AppKit
import OrbeEditorCore
import cmark_gfm
import cmark_gfm_extensions

struct PrCommentBlock: Sendable, Equatable {
  enum Kind: Sendable, Equatable {
    case text
    case code
    case suggestion(deletes: Bool)

    var isSuggestion: Bool {
      if case .suggestion = self { return true }
      return false
    }
  }

  struct QuoteBar: Sendable, Equatable {
    let x: CGFloat
    let quote: Int
  }

  struct Marker: Sendable, Equatable {
    let text: String
    let x: CGFloat
  }

  var kind: Kind
  var indent: CGFloat
  var quoteBars: [QuoteBar]
  var markers: [Marker]
  var text: ZoneStyledText
  var links: [Int: URL]
  var strikes: Set<Int>
}

enum PrCommentMarkdown {
  static let maxDepth = 8

  static func blocks(_ source: String) -> [PrCommentBlock] {
    let normalized =
      source
      .replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
      .replacingOccurrences(of: "\r", with: "\n", options: .literal)
    cmark_gfm_core_extensions_ensure_registered()
    guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT | CMARK_OPT_FOOTNOTES) else {
      return []
    }
    defer { cmark_parser_free(parser) }
    for name in ["table", "strikethrough"] {
      if let syntax = cmark_find_syntax_extension(name) {
        cmark_parser_attach_syntax_extension(parser, syntax)
      }
    }
    normalized.utf8CString.withUnsafeBufferPointer { buffer in
      cmark_parser_feed(parser, buffer.baseAddress, buffer.count - 1)
    }
    guard let document = cmark_parser_finish(parser) else { return [] }
    defer { cmark_node_free(document) }
    var converter = Converter(source: normalized)
    converter.walk(document)
    return converter.blocks
  }
}
