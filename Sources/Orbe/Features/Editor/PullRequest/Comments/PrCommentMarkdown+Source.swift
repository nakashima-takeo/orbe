import AppKit
import OrbeEditorCore
import cmark_gfm

/// cmark の節の値と、節の範囲の書かれた字（→ `PrCommentMarkdown.Converter`）。
extension PrCommentMarkdown {
  /// 段の記法の範囲の、書かれた字（行ごとに、入れ物の前置き——引用の `>` と字下げ——を外す。末尾の空白だけの行は含めない
  /// ——入れ物の終わりの行は、後ろに続く空行を含む）。
  static func writtenText(of node: Node, utf8: [UInt8], lineStarts: [Int]) -> String {
    let start = Int(cmark_node_get_start_line(node))
    let last = Int(cmark_node_get_end_line(node))
    let column = Int(cmark_node_get_start_column(node))
    // 空行なしで段落に続く表は、表の拡張が段落の型だけを替えるので、始まりの行が段落の 1 行目のまま。表の始まりは、終わりの
    // 行から行の子（頭の行と本体の行。区切りの行は子でない）の数だけ戻った行。
    var first = start
    if typeName(node) == "table" {
      var rows = 0
      var child = cmark_node_first_child(node)
      while let row = child {
        rows += 1
        child = cmark_node_next(row)
      }
      first = max(start, last - rows)
    }
    guard first >= 1, last >= first, last <= lineStarts.count else { return "" }
    var lines: [String] = []
    for line in first...last {
      let lineStart = lineStarts[line - 1]
      let end = line < lineStarts.count ? lineStarts[line] - 1 : utf8.count
      var from = lineStart
      if line == start {
        // 段の始まりの行は、始まりの桁から（項目の印・引用の `>` を含む前置きを外す）。
        from = min(end, lineStart + column - 1)
      } else {
        // 続きの行の前置きは、始まりの桁の前の空白と `>` だけ。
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

  /// HTML の字 `html` から、HTML のコメント（`<!--` から `-->` まで。閉じていなければ末尾まで）を除いた字。コメントを除いて
  /// 空白だけになった行は、行ごと除く。
  static func withoutHTMLComments(_ html: String) -> String {
    var lines: [String] = []
    var line = ""
    var lineHadComment = false
    func finishLine() {
      if !lineHadComment || !line.allSatisfy(\.isWhitespace) { lines.append(line) }
      line = ""
      lineHadComment = false
    }
    var rest = html[...]
    while true {
      let open = rest.range(of: "<!--")
      let text = rest[..<(open?.lowerBound ?? rest.endIndex)]
      for (index, piece) in text.split(separator: "\n", omittingEmptySubsequences: false)
        .enumerated()
      {
        if index > 0 { finishLine() }
        line += piece
      }
      guard let open else { break }
      lineHadComment = true
      rest = rest[open.upperBound...].range(of: "-->").map { rest[$0.upperBound...] } ?? ""
    }
    finishLine()
    return lines.joined(separator: "\n")
  }

  // MARK: - cmark の値

  static func typeName(_ node: Node) -> String {
    string(cmark_node_get_type_string(node))
  }

  static func literal(_ node: Node) -> String {
    string(cmark_node_get_literal(node))
  }

  static func string(_ pointer: UnsafePointer<CChar>?) -> String {
    pointer.map { String(cString: $0) } ?? ""
  }

  /// リンクの行き先。web とメールの URL だけを押せるリンクにする（ほかは字のまま——第三者の書いた本文から、手元の
  /// アプリやファイルを開かせない。判定はファイルシステムを調べない）。
  static func allowed(_ destination: String) -> URL? {
    UntrustedLink(destination, localHosts: []).webURL
  }

  static func style(_ font: NSFont, _ color: NSColor) -> ZoneTextStyle {
    ZoneTextStyle(font: font, color: color)
  }

  /// システムの字体の斜体（本物の斜体の字体。和文は直立のまま）。
  static func italic(_ font: NSFont) -> NSFont {
    CTFontCreateCopyWithSymbolicTraits(font as CTFont, 0, nil, .traitItalic, .traitItalic)
      .map { $0 as NSFont } ?? font
  }

  // MARK: - 脚注定義の前処理保護（parseFootnotes == false 用）

  private struct FenceState {
    let marker: UInt8
    let count: Int
    let quoteDepth: Int
    let indent: Int
  }

  /// 脚注拡張を無効にして解析する際、コードブロック外の行頭脚注定義（`[^label]:`）が CommonMark の
  /// リンク参照定義として消費・消失しないよう `[` をエスケープする。
  static func escapeFootnoteDefinitions(_ source: String) -> String {
    guard source.contains("[^") else { return source }
    var lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var activeFence: FenceState?

    for idx in lines.indices {
      let bytes = Array(lines[idx].utf8)
      if let fence = activeFence {
        let (afterQuotes, quoteDepth) = stripLeadingQuotes(in: bytes, from: 0)
        if quoteDepth < fence.quoteDepth {
          activeFence = nil
        } else if isClosingFence(in: bytes, from: afterQuotes, fence: fence) {
          activeFence = nil
          continue
        } else {
          continue
        }
      }

      let prefix = stripContainerPrefixes(in: bytes)
      if let opened = openingFence(
        in: bytes, from: prefix.offset, quoteDepth: prefix.quoteDepth, indent: prefix.indent)
      {
        activeFence = opened
        continue
      }
      if let bracketOffset = footnoteDefinitionBracketOffset(in: bytes, from: prefix.offset) {
        let insertAt = lines[idx].utf8.index(lines[idx].utf8.startIndex, offsetBy: bracketOffset)
        lines[idx].insert("\\", at: insertAt)
      }
    }
    return lines.joined(separator: "\n")
  }

  private static func stripLeadingQuotes(
    in bytes: [UInt8],
    from start: Int
  ) -> (offset: Int, count: Int) {
    var cursor = start
    var count = 0
    while let next = consumeBlockQuote(in: bytes, from: cursor) {
      cursor = next
      count += 1
    }
    return (cursor, count)
  }

  private struct ContainerPrefix {
    let offset: Int
    let quoteDepth: Int
    let indent: Int
  }

  private static func stripContainerPrefixes(in bytes: [UInt8]) -> ContainerPrefix {
    var cursor = 0
    var quoteDepth = 0
    var indent = 0
    while cursor < bytes.count {
      if let afterQuote = consumeBlockQuote(in: bytes, from: cursor) {
        cursor = afterQuote
        quoteDepth += 1
        indent = 0
      } else if let afterList = consumeListMarker(in: bytes, from: cursor) {
        indent += afterList - cursor
        cursor = afterList
      } else {
        break
      }
    }
    return ContainerPrefix(offset: cursor, quoteDepth: quoteDepth, indent: indent)
  }

  private static func consumeBlockQuote(in bytes: [UInt8], from start: Int) -> Int? {
    let cursor = skipUpToThreeSpaces(in: bytes, from: start)
    guard cursor < bytes.count, bytes[cursor] == 0x3E else { return nil }  // '>'
    let after = cursor + 1
    if after < bytes.count, bytes[after] == 0x20 { return after + 1 }
    return after
  }

  private static func consumeListMarker(in bytes: [UInt8], from start: Int) -> Int? {
    let cursor = skipUpToThreeSpaces(in: bytes, from: start)
    guard cursor < bytes.count else { return nil }
    let byte = bytes[cursor]
    let afterMarker: Int
    if byte == 0x2D || byte == 0x2B || byte == 0x2A {  // '-', '+', '*'
      afterMarker = cursor + 1
    } else if (0x30...0x39).contains(byte) {
      var digitsEnd = cursor
      while digitsEnd < bytes.count, digitsEnd - cursor < 9,
        (0x30...0x39).contains(bytes[digitsEnd])
      {
        digitsEnd += 1
      }
      guard digitsEnd < bytes.count,
        bytes[digitsEnd] == 0x2E || bytes[digitsEnd] == 0x29  // '.', ')'
      else { return nil }
      afterMarker = digitsEnd + 1
    } else {
      return nil
    }
    guard afterMarker == bytes.count || bytes[afterMarker] == 0x20 || bytes[afterMarker] == 0x09
    else { return nil }
    if afterMarker < bytes.count, bytes[afterMarker] == 0x20 { return afterMarker + 1 }
    return afterMarker
  }

  private static func openingFence(
    in bytes: [UInt8],
    from start: Int,
    quoteDepth: Int,
    indent: Int
  ) -> FenceState? {
    let cursor = skipUpToThreeSpaces(in: bytes, from: start)
    guard cursor < bytes.count else { return nil }
    let marker = bytes[cursor]
    guard marker == 0x60 || marker == 0x7E else { return nil }  // '`' or '~'
    var end = cursor
    while end < bytes.count, bytes[end] == marker { end += 1 }
    let count = end - cursor
    guard count >= 3 else { return nil }
    if marker == 0x60, bytes[end...].contains(0x60) { return nil }
    return FenceState(marker: marker, count: count, quoteDepth: quoteDepth, indent: indent)
  }

  private static func isClosingFence(
    in bytes: [UInt8],
    from start: Int,
    fence: FenceState
  ) -> Bool {
    let maxLeadSpaces = fence.indent + 3
    var cursor = start
    while cursor < bytes.count, cursor - start < maxLeadSpaces, bytes[cursor] == 0x20 {
      cursor += 1
    }
    var end = cursor
    while end < bytes.count, bytes[end] == fence.marker { end += 1 }
    guard end - cursor >= fence.count else { return false }
    while end < bytes.count {
      guard bytes[end] == 0x20 || bytes[end] == 0x09 else { return false }
      end += 1
    }
    return true
  }

  private static func footnoteDefinitionBracketOffset(in bytes: [UInt8], from start: Int) -> Int? {
    let cursor = skipUpToThreeSpaces(in: bytes, from: start)
    guard cursor + 3 < bytes.count,
      bytes[cursor] == 0x5B, bytes[cursor + 1] == 0x5E  // "[^"
    else { return nil }
    var scan = cursor + 2
    while scan < bytes.count {
      let byte = bytes[scan]
      if byte == 0x5C, scan + 1 < bytes.count {  // '\\'
        scan += 2
        continue
      }
      if byte == 0x5B { return nil }  // '['
      if byte == 0x5D {  // ']'
        guard scan + 1 < bytes.count, bytes[scan + 1] == 0x3A else { return nil }  // ':'
        return cursor
      }
      scan += 1
    }
    return nil
  }

  private static func skipUpToThreeSpaces(in bytes: [UInt8], from start: Int) -> Int {
    var cursor = start
    let limit = min(bytes.count, start + 3)
    while cursor < limit, bytes[cursor] == 0x20 { cursor += 1 }
    return cursor
  }
}
