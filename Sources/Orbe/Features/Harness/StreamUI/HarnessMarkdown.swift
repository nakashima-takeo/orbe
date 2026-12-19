import Foundation
import cmark_gfm
import cmark_gfm_extensions

/// ハーネス Assistant 本文のインライン修飾ビット集合。
struct HarnessMarkdownInlineStyle: OptionSet, Sendable, Equatable {
  let rawValue: UInt8

  static let strong = Self(rawValue: 1 << 0)
  static let emphasis = Self(rawValue: 1 << 1)
  static let strikethrough = Self(rawValue: 1 << 2)
  static let code = Self(rawValue: 1 << 3)
}

/// 同一スタイル・リンク属性を共有するインラインテキストの断片。
/// フォント・色を持たないセマンティック表現とし、見出し・引用・完了済みタスク等の文脈変調は描画層へ委ねる。
struct HarnessMarkdownInlineRun: Sendable, Equatable {
  let text: String
  let style: HarnessMarkdownInlineStyle
  let link: URL?

  init(_ text: String, style: HarnessMarkdownInlineStyle = [], link: URL? = nil) {
    self.text = text
    self.style = style
    self.link = link
  }
}

extension [HarnessMarkdownInlineRun] {
  var plainText: String {
    map(\.text).joined()
  }
}

/// GFM 表の列揃え。
enum HarnessMarkdownTableAlignment: Sendable, Equatable {
  case leading
  case center
  case trailing
}

/// GFM 表の構造化表現。
struct HarnessMarkdownTable: Sendable, Equatable {
  let alignments: [HarnessMarkdownTableAlignment]
  let headers: [[HarnessMarkdownInlineRun]]
  let rows: [[[HarnessMarkdownInlineRun]]]

  var columnCount: Int { alignments.count }
}

/// リスト種別（箇条書き・開始番号付き番号リスト）。
enum HarnessMarkdownListKind: Sendable, Equatable {
  case bullet
  case ordered(start: Int)
}

/// タスクリスト項目の完了状態（閲覧専用）。
enum HarnessMarkdownTaskState: Sendable, Equatable {
  case unchecked
  case checked
}

/// リスト 1 項目。タスクリスト項目のとき `task` が非 `nil`。
struct HarnessMarkdownListItem: Sendable, Equatable {
  let task: HarnessMarkdownTaskState?
  let blocks: [HarnessMarkdownBlock]

  var plainText: String {
    blocks.map(\.plainText).joined(separator: "\n")
  }
}

/// リストコンテナ。
struct HarnessMarkdownList: Sendable, Equatable {
  let kind: HarnessMarkdownListKind
  let isTight: Bool
  let items: [HarnessMarkdownListItem]
}

/// ハーネス Assistant 本文の構造化ブロックツリー（実ツリー深さは最大 9 に有界）。
indirect enum HarnessMarkdownBlock: Sendable, Equatable {
  case heading(level: Int, runs: [HarnessMarkdownInlineRun])
  case paragraph(runs: [HarnessMarkdownInlineRun])
  case codeBlock(language: String?, code: String)
  case table(HarnessMarkdownTable)
  case list(HarnessMarkdownList)
  case blockQuote(blocks: [HarnessMarkdownBlock])
  case thematicBreak

  /// 発言ジャンプバーのターン重み集計用ブロック数（リスト・引用の内部を再帰合算する）。
  var weightBlockCount: Int {
    switch self {
    case .heading, .paragraph, .codeBlock, .table, .thematicBreak:
      return 1
    case .blockQuote(let blocks):
      return max(1, blocks.reduce(0) { $0 + $1.weightBlockCount })
    case .list(let list):
      return max(
        1,
        list.items.reduce(0) { total, item in
          total + max(1, item.blocks.reduce(0) { $0 + $1.weightBlockCount })
        })
    }
  }

  /// ブロックのプレーンテキスト表現（テスト・簡易抽出用）。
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

/// ハーネス単一ストリームの Assistant 本文（GFM Markdown）を構造化ブロックツリーへ変換する純関数変換器。
/// Tree-sitter・フォント・色へ一切依存せず、どのスレッドからでも呼び出せる。
enum HarnessMarkdown {
  /// コンテナ（引用・リスト）の入れ子深さ上限。到達後のネストは透過または直近実リストへ兄弟展開し、
  /// 実ツリー深さを最大 9 に有界化する。
  static let maxDepth = 8

  private static let extensionNames = ["table", "strikethrough", "tasklist"]

  static func blocks(_ source: String) -> [HarnessMarkdownBlock] {
    guard !source.isEmpty else { return [] }
    let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    cmark_gfm_core_extensions_ensure_registered()
    guard let document = parseWithFootnoteProtection(normalized) else { return [] }
    defer { cmark_node_free(document) }
    var converter = Converter()
    converter.walk(document)
    return converter.blocks
  }

  private static func parseWithFootnoteProtection(_ source: String) -> Node? {
    if source.contains("[^") {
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
