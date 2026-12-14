import AppKit
import OrbeEditorCore
import cmark_gfm
import cmark_gfm_extensions

/// コメントの本文の段 1 つ——段落・見出し・箇条書きの項目の段・引用の中の段は字の段、コードブロックはコードの段、情報文字列が
/// `suggestion` のコードブロックは提案の段。どのスレッドへも渡せる値。
struct PrCommentBlock: Sendable, Equatable {
  enum Kind: Sendable, Equatable {
    case text
    case code
    /// 提案（直した後の行）。`deletes` は、直した後の行が 1 つも無い（行を消す提案）。
    case suggestion(deletes: Bool)

    var isSuggestion: Bool {
      if case .suggestion = self { return true }
      return false
    }
  }

  /// 引用の線——x（本文の左端から）と、どの引用のものか（同じ引用の続く段の間で線を繋ぐ）。
  struct QuoteBar: Sendable, Equatable {
    let x: CGFloat
    let quote: Int
  }

  /// 箇条書きの印——字と、字の左端の x（本文の左端から）。
  struct Marker: Sendable, Equatable {
    let text: String
    let x: CGFloat
  }

  var kind: Kind
  /// 本文の左端からの字下げ（pt）。箇条書きの段と引用の段ごとに深くなる。
  var indent: CGFloat
  /// 引用の線（外側の引用から順に）。
  var quoteBars: [QuoteBar]
  /// 箇条書きの印（項目の最初の段だけ。最初の子が箇条書きの項目なら、外側と内側の印を 1 行に並べる）。
  var markers: [Marker]
  var text: ZoneStyledText
  /// 見え方の番号 → リンクの行き先。
  var links: [Int: URL]
  /// 取り消し線を引く見え方の番号。
  var strikes: Set<Int>
  /// インラインコードの見え方の番号。
  var inlineCodes: Set<Int> = []
}

/// コメントの本文（GitHub の Markdown）を段の列に変換する（純関数。どのスレッドからも呼べる）。描くのは段落・インライン
/// コード・太字・斜体・取り消し線・リンク（本文に直接書いた http(s) の URL を含む）・コードブロック・提案・箇条書き・引用・見出し
/// までで、ほかの記法（表・画像・HTML・脚注など）は書かれた字のまま段落かインラインの字にする——GitHub が見せる
/// 字は欠けない。HTML のコメントは GitHub でも見えないので出さない。脚注拡張が有効なときは cmark-gfm が見せる形で出し
/// （参照は書かれたラベルのまま、定義は本文の末尾に参照された順で出し、参照されない定義と同じラベルの 2 つ目の定義は出さない）、
/// 無効なときはコードブロック・HTML・表・複数行インラインコード／HTML 外の行頭脚注定義を 2 パス AST 保護で書かれた字のまま段落として出す。
///
/// 解析は cmark-gfm（GitHub と同じ表・取り消し線の拡張。smart punctuation は付けない）で、木は cmark の走査で平らに
/// たどる——仕事も stack の深さも、入れ子の深さに依らない（深い引用の本文 1 つでスレッドの stack が溢れない）。字下げは
/// 入れ子 `maxDepth` 段までで、それより深い段はその段と同じ字下げで出す。
private struct PrMarkdownTypeface: Equatable, @unchecked Sendable {
  let font: CTFont
}

enum PrCommentMarkdown {
  /// 変換層の見た目定義（字体・文字色・インデント・suggestion 解釈有無）。`EditorStyle` に依存せずどのスレッドへも渡せる。
  struct Style: Sendable, Equatable {
    private var bodyTypeface: PrMarkdownTypeface
    private var strongTypeface: PrMarkdownTypeface
    private var codeTypeface: PrMarkdownTypeface

    var bodyFont: NSFont { bodyTypeface.font as NSFont }
    var strongFont: NSFont { strongTypeface.font as NSFont }
    var codeFont: NSFont { codeTypeface.font as NSFont }
    let textColor: NSColor
    let quotedTextColor: NSColor
    let linkColor: NSColor
    let codeTextColor: NSColor
    let inlineCodeTextColor: NSColor
    let inlineCodePadding: CGFloat
    let listIndent: CGFloat
    let listMarkerGap: CGFloat
    let quoteBarWidth: CGFloat
    let quoteGap: CGFloat
    let parseSuggestions: Bool
    let parseFootnotes: Bool

    init(
      bodyFont: NSFont,
      strongFont: NSFont,
      codeFont: NSFont,
      textColor: NSColor,
      quotedTextColor: NSColor,
      linkColor: NSColor,
      codeTextColor: NSColor,
      inlineCodeTextColor: NSColor,
      inlineCodePadding: CGFloat = 0,
      listIndent: CGFloat,
      listMarkerGap: CGFloat,
      quoteBarWidth: CGFloat,
      quoteGap: CGFloat,
      parseSuggestions: Bool,
      parseFootnotes: Bool = true
    ) {
      self.bodyTypeface = PrMarkdownTypeface(font: bodyFont as CTFont)
      self.strongTypeface = PrMarkdownTypeface(font: strongFont as CTFont)
      self.codeTypeface = PrMarkdownTypeface(font: codeFont as CTFont)
      self.textColor = textColor
      self.quotedTextColor = quotedTextColor
      self.linkColor = linkColor
      self.codeTextColor = codeTextColor
      self.inlineCodeTextColor = inlineCodeTextColor
      self.inlineCodePadding = inlineCodePadding
      self.listIndent = listIndent
      self.listMarkerGap = listMarkerGap
      self.quoteBarWidth = quoteBarWidth
      self.quoteGap = quoteGap
      self.parseSuggestions = parseSuggestions
      self.parseFootnotes = parseFootnotes
    }

    static let prComment = Style(
      bodyFont: Theme.Typography.editorPrThreadBody,
      strongFont: Theme.Typography.editorPrThreadBodyStrong,
      codeFont: Theme.Typography.editorPrThreadCode,
      textColor: Theme.Color.editorText,
      quotedTextColor: Theme.Color.editorMuted,
      linkColor: Theme.Color.accentBright,
      codeTextColor: Theme.Color.editorText,
      inlineCodeTextColor: Theme.Color.accentBright,
      inlineCodePadding: Theme.Layout.editorPrInlineCodePad,
      listIndent: Theme.Layout.editorPrBodyListIndent,
      listMarkerGap: Theme.Layout.editorPrBodyListMarkerGap,
      quoteBarWidth: Theme.Layout.editorPrBodyQuoteBar,
      quoteGap: Theme.Layout.editorPrBodyQuoteGap,
      parseSuggestions: true,
      parseFootnotes: true
    )
  }

  /// 字下げする入れ子（引用と箇条書き）の段の数の上限。
  static let maxDepth = 8

  static func blocks(_ source: String, style: Style = .prComment) -> [PrCommentBlock] {
    // 改行を LF にそろえる（cmark は CR と CRLF も行の終わりに数えるが、書かれた字を切り出す行は LF で数える）。
    let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    cmark_gfm_core_extensions_ensure_registered()
    let resolved: (source: String, document: Node)
    if !style.parseFootnotes, normalized.contains("[^") {
      // 脚注拡張を無効にするスタイルでは、非エスケープ構文外の行頭脚注定義がリンク参照定義として消費されないよう保護する。
      guard
        let first = parseDocument(normalized, options: CMARK_OPT_DEFAULT | CMARK_OPT_SOURCEPOS)
      else { return [] }
      if let escaped = escapeFootnoteDefinitions(in: normalized, document: first) {
        cmark_node_free(first)
        guard let second = parseDocument(escaped, options: CMARK_OPT_DEFAULT) else { return [] }
        resolved = (escaped, second)
      } else {
        resolved = (normalized, first)
      }
    } else {
      let options = CMARK_OPT_DEFAULT | (style.parseFootnotes ? CMARK_OPT_FOOTNOTES : 0)
      guard let document = parseDocument(normalized, options: options) else { return [] }
      resolved = (normalized, document)
    }
    defer { cmark_node_free(resolved.document) }
    var converter = Converter(source: resolved.source, style: style)
    converter.walk(resolved.document)
    return converter.blocks
  }

  private static func parseDocument(_ source: String, options: Int32) -> Node? {
    guard let parser = cmark_parser_new(options) else { return nil }
    defer { cmark_parser_free(parser) }
    for name in ["table", "strikethrough"] {
      if let syntax = cmark_find_syntax_extension(name) {
        cmark_parser_attach_syntax_extension(parser, syntax)
      }
    }
    source.utf8CString.withUnsafeBufferPointer { buffer in
      cmark_parser_feed(parser, buffer.baseAddress, buffer.count - 1)
    }
    return cmark_parser_finish(parser)
  }
}
