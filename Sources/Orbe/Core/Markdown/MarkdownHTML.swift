import Foundation
import cmark_gfm
import cmark_gfm_extensions

struct MarkdownHTML: Sendable {
  struct CodeBlock: Sendable {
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
        cmark_iter_reset(iterator, node, CMARK_EVENT_EXIT)
      } else if type == CMARK_NODE_HTML_BLOCK || type == CMARK_NODE_HTML_INLINE {
        let escaped = MarkdownFootnotes.literal(node)
          .replacingOccurrences(of: "&", with: "&amp;", options: .literal)
          .replacingOccurrences(of: "<", with: "&lt;", options: .literal)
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

struct MarkdownLines: Sendable {
  private(set) var utf8: [UInt8] = []
  private(set) var starts = [0]
  private var origins = [0]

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

  func offset(at point: Point) -> Int {
    let line = min(max(point.line, 1), starts.count) - 1
    let end = starts[line] + min(max(point.column, 1) - 1, end(of: line) - starts[line])
    return utf8[starts[line]..<end].reduce(origins[line]) { $0 + Self.units($1) }
  }

  fileprivate mutating func blankFrontMatter() {
    guard isRule("---", 0),
      let last = (1..<starts.count).first(where: { isRule("---", $0) || isRule("...", $0) }),
      last > 1, isKey(1), (2..<last).allSatisfy({ isKey($0) || continuesKey($0) })
    else { return }
    for index in 0..<end(of: last) where utf8[index] != 0x0A { utf8[index] = 0x20 }
  }

  private func isKey(_ line: Int) -> Bool {
    let text = String(bytes: utf8[starts[line]..<end(of: line)], encoding: .utf8)
    return text?.firstMatch(of: #/^[^\s#\->|*+`\[\]{}][^:]*:(\s|$)/#) != nil
  }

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

  private func end(of line: Int) -> Int {
    line + 1 < starts.count ? starts[line + 1] - 1 : utf8.count
  }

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
