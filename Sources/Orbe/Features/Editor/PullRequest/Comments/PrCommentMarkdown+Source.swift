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
    let first =
      typeName(node) == "table" ? tableStartLine(of: node, start: start, last: last) : start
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

  // MARK: - 脚注定義の 2 パス AST 保護（parseFootnotes == false 用）

  /// 1 パス目 AST から非エスケープ構文の行範囲を保護し、保護外の行頭脚注定義（`[^label]:`）の `[` を
  /// エスケープする。書き換え対象が 0 件のときは `nil` を返し 1 パス目 AST の再利用を許可する。
  static func escapeFootnoteDefinitions(in source: String, document: Node) -> String? {
    let protectedLines = protectedFootnoteLines(in: document)
    var lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var changed = false
    for idx in lines.indices {
      guard !protectedLines.contains(idx + 1) else { continue }
      let bytes = Array(lines[idx].utf8)
      let offset = skipContainerPrefixes(in: bytes)
      if let bracketOffset = footnoteDefinitionBracketOffset(in: bytes, from: offset) {
        let insertAt = lines[idx].utf8.index(lines[idx].utf8.startIndex, offsetBy: bracketOffset)
        lines[idx].insert("\\", at: insertAt)
        changed = true
      }
    }
    return changed ? lines.joined(separator: "\n") : nil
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

  private static func protectedFootnoteLines(in document: Node) -> IndexSet {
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
        // cmark-gfm は未閉鎖フェンスのコンテナ脱出時に end_line を脱出行まで進めるため literal 行数から算出する。
        let bodyLines = lineCount(of: literal(node))
        let end = isFencedCodeBlock(node) ? start + bodyLines : start + max(1, bodyLines) - 1
        protected.insert(integersIn: start...end)
      case CMARK_NODE_HTML_BLOCK:
        // cmark-gfm は複数行 HTML ブロック（type 1〜5）の終端行で end_line が 1 行欠けるため literal 行数から算出する。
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
    var cursor = 0
    while cursor < bytes.count {
      cursor = skipSpacesAndTabs(in: bytes, from: cursor)
      guard cursor < bytes.count else { break }
      if bytes[cursor] == 0x3E {  // '>'
        cursor += 1
        continue
      }
      if let afterList = consumeListMarker(in: bytes, from: cursor) {
        cursor = afterList
        continue
      }
      break
    }
    return cursor
  }

  private static func consumeListMarker(in bytes: [UInt8], from start: Int) -> Int? {
    guard start < bytes.count else { return nil }
    let byte = bytes[start]
    let afterMarker: Int
    if byte == 0x2D || byte == 0x2B || byte == 0x2A {  // '-', '+', '*'
      afterMarker = start + 1
    } else if (0x30...0x39).contains(byte) {
      var digitsEnd = start
      while digitsEnd < bytes.count, digitsEnd - start < 9,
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
    guard afterMarker < bytes.count,
      bytes[afterMarker] == 0x20 || bytes[afterMarker] == 0x09
    else { return nil }
    return afterMarker + 1
  }

  private static func footnoteDefinitionBracketOffset(in bytes: [UInt8], from start: Int) -> Int? {
    guard start + 3 < bytes.count,
      bytes[start] == 0x5B, bytes[start + 1] == 0x5E  // "[^"
    else { return nil }
    var scan = start + 2
    while scan < bytes.count {
      let byte = bytes[scan]
      if byte == 0x5C, scan + 1 < bytes.count {  // '\\'
        scan += 2
        continue
      }
      if byte == 0x5B { return nil }  // '['
      if byte == 0x5D {  // ']'
        guard scan + 1 < bytes.count, bytes[scan + 1] == 0x3A else { return nil }  // ':'
        return start
      }
      scan += 1
    }
    return nil
  }

  private static func skipSpacesAndTabs(in bytes: [UInt8], from start: Int) -> Int {
    var cursor = start
    while cursor < bytes.count, bytes[cursor] == 0x20 || bytes[cursor] == 0x09 {
      cursor += 1
    }
    return cursor
  }
}
