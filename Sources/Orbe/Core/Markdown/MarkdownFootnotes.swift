import Foundation
import cmark_gfm

enum MarkdownFootnotes {
  typealias Node = UnsafeMutablePointer<cmark_node>

  static func escapeDefinitions(in source: String, document: Node) -> String? {
    let protected = protectedLines(in: document)
    var lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var changed = false
    for idx in lines.indices {
      guard !protected.contains(idx + 1) else { continue }
      let bytes = Array(lines[idx].utf8)
      let offset = skipContainerPrefixes(in: bytes)
      if let bracketOffset = definitionBracketOffset(in: bytes, from: offset) {
        let insertAt = lines[idx].utf8.index(lines[idx].utf8.startIndex, offsetBy: bracketOffset)
        lines[idx].insert("\\", at: insertAt)
        changed = true
      }
    }
    return changed ? lines.joined(separator: "\n") : nil
  }

  private static func protectedLines(in document: Node) -> IndexSet {
    guard let iterator = cmark_iter_new(document) else { return IndexSet() }
    defer { cmark_iter_free(iterator) }
    var protected = IndexSet()
    while true {
      let event = cmark_iter_next(iterator)
      if event == CMARK_EVENT_DONE { break }
      guard event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(iterator) else { continue }
      let type = cmark_node_get_type(node)
      let start = Int(cmark_node_get_start_line(node))
      let last = Int(cmark_node_get_end_line(node))
      guard start >= 1 else { continue }
      switch type {
      case CMARK_NODE_CODE_BLOCK:
        let bodyLines = lineCount(of: literal(node))
        let end = isFencedCodeBlock(node) ? start + bodyLines : start + max(1, bodyLines) - 1
        protected.insert(integersIn: start...end)
      case CMARK_NODE_HTML_BLOCK:
        let htmlLines = max(1, lineCount(of: literal(node)))
        protected.insert(integersIn: start...(start + htmlLines - 1))
      case CMARK_NODE_CODE, CMARK_NODE_HTML_INLINE:
        if last > start {
          protected.insert(integersIn: start...last)
        }
      default:
        if typeName(node) == "table", last >= start {
          let first = tableStartLine(of: node, start: start, last: last)
          if first >= 1, last >= first {
            protected.insert(integersIn: first...last)
          }
        }
      }
    }
    return protected
  }

  struct SourceIndex {
    let utf8: [UInt8]
    let lineStarts: [Int]

    init(source: String) {
      let bytes = Array(source.utf8)
      var starts = [0]
      for (offset, byte) in bytes.enumerated() where byte == UInt8(ascii: "\n") {
        starts.append(offset + 1)
      }
      self.utf8 = bytes
      self.lineStarts = starts
    }

    func lineSlice(_ line: Int) -> ArraySlice<UInt8>? {
      guard line >= 1, line <= lineStarts.count else { return nil }
      let start = lineStarts[line - 1]
      let end = line < lineStarts.count ? lineStarts[line] - 1 : utf8.count
      return utf8[start..<max(start, end)]
    }

    func writtenText(of node: Node) -> String {
      let start = Int(cmark_node_get_start_line(node))
      let last = Int(cmark_node_get_end_line(node))
      let column = Int(cmark_node_get_start_column(node))
      let first =
        MarkdownFootnotes.typeName(node) == "table"
        ? MarkdownFootnotes.tableStartLine(of: node, start: start, last: last) : start
      guard first >= 1, last >= first, last <= lineStarts.count else { return "" }
      var lines: [String] = []
      lines.reserveCapacity(last - first + 1)
      for line in first...last {
        let lineStart = lineStarts[line - 1]
        let end = line < lineStarts.count ? lineStarts[line] - 1 : utf8.count
        var from = lineStart
        let colLimit = min(end, lineStart + max(0, column - 1))
        if line == start {
          from = colLimit
        } else {
          while from < colLimit,
            utf8[from] == UInt8(ascii: " ") || utf8[from] == UInt8(ascii: "\t")
              || utf8[from] == UInt8(ascii: ">")
          {
            from += 1
          }
        }
        lines.append(String(bytes: utf8[from..<max(from, end)], encoding: .utf8) ?? "")
      }
      while lines.count > 1, let tail = lines.last,
        tail.allSatisfy({ $0 == " " || $0 == "\t" })
      {
        lines.removeLast()
      }
      return lines.joined(separator: "\n")
    }
  }

  static func tableStartLine(of node: Node, start: Int, last: Int) -> Int {
    var rows = 0
    var child = cmark_node_first_child(node)
    while let row = child {
      rows += 1
      child = cmark_node_next(row)
    }
    return max(start, last - rows)
  }

  static func typeName(_ node: Node) -> String {
    cmark_node_get_type_string(node).map { String(cString: $0) } ?? ""
  }

  static func literal(_ node: Node) -> String {
    cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
  }

  private static func lineCount(of text: String) -> Int {
    let utf8 = text.utf8
    guard !utf8.isEmpty else { return 0 }
    var newlines = 0
    for byte in utf8 where byte == 0x0A {
      newlines += 1
    }
    return utf8.last == 0x0A ? newlines : newlines + 1
  }

  private static func isFencedCodeBlock(_ node: Node) -> Bool {
    var length: Int32 = 0
    var offset: Int32 = 0
    var character: CChar = 0
    return cmark_node_get_fenced(node, &length, &offset, &character) != 0
  }

  private static func skipContainerPrefixes(in bytes: [UInt8]) -> Int {
    let slice = bytes[...]
    var cursor = slice.startIndex
    while cursor < slice.endIndex {
      cursor = skipSpacesAndTabs(in: slice, from: cursor)
      guard cursor < slice.endIndex else { break }
      if slice[cursor] == UInt8(ascii: ">") {
        cursor += 1
        continue
      }
      if let afterList = consumeListMarker(in: slice, from: cursor) {
        cursor = afterList
        if let parsed = parseTaskListMarker(in: slice, from: cursor) {
          cursor = parsed.nextOffset
        }
        continue
      }
      break
    }
    return cursor
  }

  static func consumeListMarker(in bytes: ArraySlice<UInt8>, from start: Int) -> Int? {
    guard start < bytes.endIndex else { return nil }
    let byte = bytes[start]
    let afterMarker: Int
    if byte == UInt8(ascii: "-") || byte == UInt8(ascii: "+") || byte == UInt8(ascii: "*") {
      afterMarker = start + 1
    } else if (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) {
      var digitsEnd = start
      while digitsEnd < bytes.endIndex, digitsEnd - start < 9,
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[digitsEnd])
      {
        digitsEnd += 1
      }
      guard digitsEnd < bytes.endIndex,
        bytes[digitsEnd] == UInt8(ascii: ".") || bytes[digitsEnd] == UInt8(ascii: ")")
      else { return nil }
      afterMarker = digitsEnd + 1
    } else {
      return nil
    }
    guard afterMarker < bytes.endIndex,
      bytes[afterMarker] == UInt8(ascii: " ") || bytes[afterMarker] == UInt8(ascii: "\t")
    else { return nil }
    return afterMarker + 1
  }

  static func parseTaskListMarker(
    in bytes: ArraySlice<UInt8>, from start: Int
  ) -> (isChecked: Bool, nextOffset: Int)? {
    var cursor = start
    while cursor < bytes.endIndex, isTaskSpace(bytes[cursor]) {
      cursor += 1
    }
    guard cursor + 3 < bytes.endIndex,
      bytes[cursor] == UInt8(ascii: "["),
      bytes[cursor + 2] == UInt8(ascii: "]"),
      isTaskSpace(bytes[cursor + 3])
    else { return nil }
    switch bytes[cursor + 1] {
    case UInt8(ascii: " "): return (isChecked: false, nextOffset: cursor + 4)
    case UInt8(ascii: "x"), UInt8(ascii: "X"): return (isChecked: true, nextOffset: cursor + 4)
    default: return nil
    }
  }

  private static func isTaskSpace(_ byte: UInt8) -> Bool {
    byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") || byte == 0x0B || byte == 0x0C
  }

  private static func definitionBracketOffset(in bytes: [UInt8], from start: Int) -> Int? {
    guard start + 3 < bytes.count,
      bytes[start] == 0x5B, bytes[start + 1] == 0x5E
    else { return nil }
    var scan = start + 2
    while scan < bytes.count {
      let byte = bytes[scan]
      if byte == 0x5C, scan + 1 < bytes.count {
        scan += 2
        continue
      }
      if byte == 0x5B { return nil }
      if byte == 0x5D {
        guard scan + 1 < bytes.count, bytes[scan + 1] == 0x3A else { return nil }
        return start
      }
      scan += 1
    }
    return nil
  }

  private static func skipSpacesAndTabs(in bytes: ArraySlice<UInt8>, from start: Int) -> Int {
    var cursor = start
    while cursor < bytes.endIndex,
      bytes[cursor] == UInt8(ascii: " ") || bytes[cursor] == UInt8(ascii: "\t")
    {
      cursor += 1
    }
    return cursor
  }
}
