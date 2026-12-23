import Foundation
import cmark_gfm
import cmark_gfm_extensions

/// Markdown の本文から作る HTML。GFM の表・取り消し線・タスクリスト・裸の URL を読み、文書に書かれた HTML は、要素 `orbe-html` で
/// 包んだ字にして残す（読んで安全にするのは受け取る側）。先頭の front matter は出さない。ブロックには元の範囲の印
/// （`data-sourcepos`）が付き、その行と桁は `lines` で本文の位置に直せる。
struct MarkdownHTML: Sendable {
  /// 言語名の付いたコードブロック。
  struct CodeBlock: Sendable {
    /// 始まりの行（囲みがあれば囲みの行）。
    let line: Int
    let code: String
    let language: String
  }

  let html: String
  let codeBlocks: [CodeBlock]
  let lines: MarkdownLines

  init(_ text: String) {
    var lines = MarkdownLines(text)
    lines.blankFrontMatter()
    self.lines = lines
    cmark_gfm_core_extensions_ensure_registered()
    let source = String(bytes: lines.utf8, encoding: .utf8) ?? ""
    var written = source
    guard var document = Self.parse(source) else {
      html = ""
      codeBlocks = []
      return
    }
    defer { cmark_node_free(document) }
    if source.utf8.contains("[^".utf8),
      let escaped = MarkdownFootnotes.escapeDefinitions(in: source, document: document),
      let parsed = Self.parse(escaped)
    {
      cmark_node_free(document)
      document = parsed
      written = escaped
    }
    codeBlocks = Self.settle(document, source: written)
    let rendered = cmark_render_html(document, Self.options, nil)
    defer { free(rendered) }
    html = rendered.map { String(cString: $0) } ?? ""
  }

  private static let options = CMARK_OPT_DEFAULT | CMARK_OPT_SOURCEPOS | CMARK_OPT_UNSAFE

  private static func parse(_ source: String) -> MarkdownFootnotes.Node? {
    guard let parser = cmark_parser_new(options) else { return nil }
    defer { cmark_parser_free(parser) }
    for name in ["table", "strikethrough", "tasklist", "autolink"] {
      cmark_find_syntax_extension(name).map {
        _ = cmark_parser_attach_syntax_extension(parser, $0)
      }
    }
    var source = source
    source.withUTF8 { bytes in
      bytes.withMemoryRebound(to: CChar.self) {
        cmark_parser_feed(parser, $0.baseAddress, $0.count)
      }
    }
    return cmark_parser_finish(parser)
  }

  /// タスクの完了を、原文の行頭の印に合わせ（cmark は、本文に `[x]` を含む未完了のタスクも完了と読む）、書かれた HTML を字として
  /// 包み（Markdown から作った HTML と見分けられる）、段落に続く表の範囲を分け（→ `separate`）、言語名の付いたコードブロックを
  /// 集める。
  private static func settle(_ document: MarkdownFootnotes.Node, source: String) -> [CodeBlock] {
    guard let iterator = cmark_iter_new(document) else { return [] }
    defer { cmark_iter_free(iterator) }
    let index = MarkdownFootnotes.SourceIndex(source: source)
    var codeBlocks: [CodeBlock] = []
    while true {
      let event = cmark_iter_next(iterator)
      if event == CMARK_EVENT_DONE { return codeBlocks }
      guard event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(iterator) else { continue }
      let line = Int(cmark_node_get_start_line(node))
      let type = cmark_node_get_type(node)
      if type == CMARK_NODE_IMAGE {
        // 中身は代替テキストの属性になり、要素を置けない。
        cmark_iter_reset(iterator, node, CMARK_EVENT_EXIT)
      } else if type == CMARK_NODE_HTML_BLOCK || type == CMARK_NODE_HTML_INLINE {
        let escaped = MarkdownFootnotes.literal(node)
          .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        cmark_node_set_literal(node, "<orbe-html>\(escaped)</orbe-html>")
      } else if type == CMARK_NODE_CODE_BLOCK {
        let language = cmark_node_get_fence_info(node).map { String(cString: $0) } ?? ""
        guard !language.isEmpty else { continue }
        codeBlocks.append(
          CodeBlock(line: line, code: MarkdownFootnotes.literal(node), language: language))
      } else if MarkdownFootnotes.typeName(node) == "tasklist", let bytes = index.lineSlice(line),
        let marker = MarkdownFootnotes.consumeListMarker(
          in: bytes, from: bytes.startIndex + Int(cmark_node_get_start_column(node)) - 1),
        let task = MarkdownFootnotes.parseTaskListMarker(in: bytes, from: marker)
      {
        cmark_gfm_extensions_set_tasklist_item_checked(node, task.isChecked)
      } else if MarkdownFootnotes.typeName(node) == "table",
        let paragraph = cmark_node_previous(node), paragraph.pointee.start_line == 0
      {
        separate(paragraph, from: node)
      }
    }
  }

  /// 空行なしで段落に続く表の範囲を、段落と表に分ける（cmark は、段落に範囲を付けず、表と頭の行の始まりを段落の始まりのままに
  /// する）。
  private static func separate(
    _ paragraph: MarkdownFootnotes.Node, from table: MarkdownFootnotes.Node
  ) {
    let start = table.pointee.start_line
    let header = Int32(
      MarkdownFootnotes.tableStartLine(
        of: table, start: Int(start), last: Int(table.pointee.end_line)))
    paragraph.pointee.start_line = start
    paragraph.pointee.start_column = table.pointee.start_column
    paragraph.pointee.end_line = header
    paragraph.pointee.end_column = 0
    table.pointee.start_line = header
    guard let row = cmark_node_first_child(table) else { return }
    row.pointee.start_line = header
    row.pointee.end_line = header + 1
    row.pointee.end_column = 0
  }
}

/// Markdown の変換器が読む行と、本文の位置の対応。変換器は改行を LF に揃えた UTF-8 を行と桁で数え、本文は UTF-16 で数える。
struct MarkdownLines: Sendable {
  /// 改行を LF に揃えた本文。
  private(set) var utf8: [UInt8] = []
  /// 各行の始まり（`utf8` の中のバイト数）。
  private(set) var starts = [0]
  /// 各行の始まり（本文の中の UTF-16 の数）。
  private var origins = [0]

  /// 行と桁。どちらも 1 から数え、桁は UTF-8 のバイト数。
  struct Point: Equatable, Sendable {
    var line: Int
    var column: Int
  }

  init(_ text: String) {
    utf8.reserveCapacity(text.utf8.count)
    var origin = 0
    var isAfterReturn = false
    for byte in text.utf8 {
      origin += Self.units(byte)
      if isAfterReturn, byte == 0x0A {
        origins[origins.count - 1] = origin
        isAfterReturn = false
        continue
      }
      isAfterReturn = byte == 0x0D
      utf8.append(isAfterReturn ? 0x0A : byte)
      guard byte == 0x0A || isAfterReturn else { continue }
      starts.append(utf8.count)
      origins.append(origin)
    }
  }

  /// 本文の位置 `offset` の行と桁。
  func point(at offset: Int) -> Point {
    let line = Self.last(in: origins, notAfter: offset)
    var rest = offset - origins[line]
    var at = starts[line]
    let end = end(of: line)
    while at < end, rest > 0 {
      rest -= Self.units(utf8[at])
      at += 1
      while at < end, utf8[at] & 0xC0 == 0x80 { at += 1 }
    }
    return Point(line: line + 1, column: at - starts[line] + 1)
  }

  /// 行と桁の、本文の位置。行の外を指していれば、その行の端。
  func offset(at point: Point) -> Int {
    let line = min(max(point.line, 1), starts.count) - 1
    let end = starts[line] + min(max(point.column, 1) - 1, end(of: line) - starts[line])
    return utf8[starts[line]..<end].reduce(origins[line]) { $0 + Self.units($1) }
  }

  /// 先頭の front matter を、同じ長さの空白の行に替える（ほかの行の位置は動かない）。閉じる行までが設定の形の行でなければ、
  /// 区切り線で始まる本文とみなして残す。
  fileprivate mutating func blankFrontMatter() {
    guard isRule("---", 0),
      let last = (1..<starts.count).first(where: { isRule("---", $0) || isRule("...", $0) }),
      last > 1, isKey(1), (2..<last).allSatisfy({ isKey($0) || continuesKey($0) })
    else { return }
    for index in 0..<end(of: last) where utf8[index] != 0x0A { utf8[index] = 0x20 }
  }

  /// YAML のキーの行。
  private func isKey(_ line: Int) -> Bool {
    let text = String(bytes: utf8[starts[line]..<end(of: line)], encoding: .utf8)
    return text?.firstMatch(of: #/^[^\s#\->|*+`\[\]{}][^:]*:(\s|$)/#) != nil
  }

  /// YAML のキーに続く行——空の行・字下げした行・並びの項目・コメント。
  private func continuesKey(_ line: Int) -> Bool {
    let bytes = utf8[starts[line]..<end(of: line)]
    guard let first = bytes.first else { return true }
    return first == 0x20 || first == 0x09 || first == 0x23 || bytes.starts(with: "- ".utf8)
  }

  private func isRule(_ mark: String, _ line: Int) -> Bool {
    let bytes = utf8[starts[line]..<end(of: line)]
    return bytes.starts(with: mark.utf8)
      && bytes.dropFirst(mark.utf8.count).allSatisfy { $0 == 0x20 || $0 == 0x09 }
  }

  /// 行 `line`（0 から）の、改行の前の位置。
  private func end(of line: Int) -> Int {
    line + 1 < starts.count ? starts[line + 1] - 1 : utf8.count
  }

  /// 先頭のバイトが `byte` の字の UTF-16 の数（続きのバイトは 0）。
  private static func units(_ byte: UInt8) -> Int {
    byte & 0xC0 == 0x80 ? 0 : byte >= 0xF0 ? 2 : 1
  }

  private static func last(in starts: [Int], notAfter offset: Int) -> Int {
    var low = 0
    var high = starts.count
    while high - low > 1 {
      let middle = (low + high) / 2
      if starts[middle] <= offset { low = middle } else { high = middle }
    }
    return low
  }
}
