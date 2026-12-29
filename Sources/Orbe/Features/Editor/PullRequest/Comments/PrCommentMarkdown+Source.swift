import AppKit
import OrbeEditorCore
import cmark_gfm

extension PrCommentMarkdown {
  static func writtenText(of node: Node, utf8: [UInt8], lineStarts: [Int]) -> String {
    let start = Int(cmark_node_get_start_line(node))
    let last = Int(cmark_node_get_end_line(node))
    let column = Int(cmark_node_get_start_column(node))
    let first =
      typeName(node) == "table" ? tableStartLine(of: node, start: start, last: last) : start
    guard first >= 1, last >= first, last <= lineStarts.count else { return "" }
    var lines: [String] = []
    for line in first...last {
      let lineStart = lineStarts[line - 1]
      let end = line < lineStarts.count ? lineStarts[line] - 1 : utf8.count
      var from = lineStart
      if line == start {
        from = min(end, lineStart + column - 1)
      } else {
        while from < min(end, lineStart + column - 1), [0x20, 0x09, 0x3E].contains(utf8[from]) {
          from += 1
        }
      }
      lines.append(String(bytes: utf8[from..<max(from, end)], encoding: .utf8) ?? "")
    }
    while lines.count > 1, let tail = lines.last, tail.allSatisfy({ $0 == " " || $0 == "\t" }) {
      lines.removeLast()
    }
    return lines.joined(separator: "\n")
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

  static func allowed(_ destination: String) -> URL? {
    UntrustedLink(destination, localHosts: []).webURL
  }

  static func style(_ font: NSFont, _ color: NSColor) -> ZoneTextStyle {
    ZoneTextStyle(font: font, color: color)
  }

  static func italic(_ font: NSFont) -> NSFont {
    CTFontCreateCopyWithSymbolicTraits(font as CTFont, 0, nil, .traitItalic, .traitItalic)
      .map { $0 as NSFont } ?? font
  }

  private static func tableStartLine(of node: Node, start: Int, last: Int) -> Int {
    var rows = 0
    var child = cmark_node_first_child(node)
    while let row = child {
      rows += 1
      child = cmark_node_next(row)
    }
    return max(start, last - rows)
  }
}
