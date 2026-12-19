import Foundation
import cmark_gfm

/// 脚注拡張を無効化したハーネス Markdown 変換における 2 パス AST 脚注定義保護。
/// コードブロック・HTML・表・複数行インラインコード／HTML 外の行頭脚注定義（`[^label]:`）が
/// cmark-gfm によりリンク参照定義として消費されないよう、`[` 直前へ `\` を挿入して原文を保つ。
extension HarnessMarkdown {
  /// 1 パス目 AST から非エスケープ構文の行範囲を保護し、保護外の行頭脚注定義の `[` をエスケープする。
  /// 書き換え対象が 0 件のときは `nil` を返し 1 パス目 AST の再利用を許可する。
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
        // 未閉鎖フェンスのコンテナ脱出時に end_line が脱出行まで進むため literal 行数から算出する。
        let bodyLines = lineCount(of: literal(node))
        let end = isFencedCodeBlock(node) ? start + bodyLines : start + max(1, bodyLines) - 1
        protected.insert(integersIn: start...end)
      case CMARK_NODE_HTML_BLOCK:
        // 複数行 HTML ブロックの終端行で end_line が 1 行欠けるため literal 行数から算出する。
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

  private static func tableStartLine(of node: Node, start: Int, last: Int) -> Int {
    var rows = 0
    var child = cmark_node_first_child(node)
    while let row = child {
      rows += 1
      child = cmark_node_next(row)
    }
    return max(start, last - rows)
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
        // タスクリスト接頭辞（`[ ] ` / `[x] ` / `[X] `）もスキップして脚注定義を検出する。
        if let afterTask = consumeTaskListMarker(in: bytes, from: cursor) {
          cursor = afterTask
        }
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

  private static func consumeTaskListMarker(in bytes: [UInt8], from start: Int) -> Int? {
    let cursor = skipSpacesAndTabs(in: bytes, from: start)
    guard cursor + 3 < bytes.count,
      bytes[cursor] == 0x5B,  // '['
      bytes[cursor + 1] == 0x20 || bytes[cursor + 1] == 0x78 || bytes[cursor + 1] == 0x58,
      bytes[cursor + 2] == 0x5D,  // ']'
      bytes[cursor + 3] == 0x20 || bytes[cursor + 3] == 0x09
    else { return nil }
    return cursor + 4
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
