import Foundation

/// YAML 1.2 のブロックスカラー（`|` リテラル・`>` 折り畳み、chomp 指定 `-`/`+`、インデント指定 1〜9）。
extension HarnessSkillDocumentParser {
  private enum BlockStyle {
    case literal
    case folded
  }

  private enum BlockChomp {
    case clip
    case strip
    case keep
  }

  private enum BlockLine {
    case empty
    case text(String, moreIndented: Bool)
  }

  private struct BlockHeader {
    let style: BlockStyle
    let chomp: BlockChomp
    let explicitIndent: Int?
  }

  /// `lines[start...]` から本文を集め、復号した文字列と次に読む行の位置を返す。
  static func parseBlockScalar(
    header: ScalarSlice, lines: [ScalarSlice], from start: Int
  ) throws -> (String, Int) {
    let parsed = try parseBlockHeader(header, lineNumber: firstFrontmatterLine + start - 1)
    let indent = try parsed.explicitIndent ?? detectBlockIndent(lines: lines, from: start)
    var collected: [BlockLine] = []
    var index = start
    while index < lines.count {
      let line = lines[index]
      let spaces = try countIndent(line, upTo: indent, lineNumber: firstFrontmatterLine + index)
      if indent == 0 || spaces < indent {
        guard line.allSatisfy({ $0 == " " }) else { break }
        collected.append(.empty)
        index += 1
        continue
      }
      let content = line.dropFirst(indent)
      if content.isEmpty {
        collected.append(.empty)
      } else {
        let moreIndented = content.first.map(isHorizontalSpace) ?? false
        collected.append(.text(String(content), moreIndented: moreIndented))
      }
      index += 1
    }
    return (decodeBlockLines(collected, style: parsed.style, chomp: parsed.chomp), index)
  }

  private static func parseBlockHeader(_ header: ScalarSlice, lineNumber: Int) throws -> BlockHeader
  {
    let style: BlockStyle = header.first == "|" ? .literal : .folded
    var chomp: BlockChomp?
    var explicitIndent: Int?
    var index = header.index(after: header.startIndex)
    while index < header.endIndex {
      let scalar = header[index]
      if isHorizontalSpace(scalar) {
        try verifyTrailingComment(header[index...], lineNumber: lineNumber)
        break
      }
      if scalar == "-" || scalar == "+", chomp == nil {
        chomp = scalar == "-" ? .strip : .keep
      } else if scalar.value >= 0x31, scalar.value <= 0x39, explicitIndent == nil {
        explicitIndent = Int(scalar.value - 0x30)
      } else {
        throw failure(.invalidSyntax, "ブロックスカラーのヘッダが不正です。", line: lineNumber)
      }
      index = header.index(after: index)
    }
    return BlockHeader(style: style, chomp: chomp ?? .clip, explicitIndent: explicitIndent)
  }

  /// 最初の非空行のインデントを本文のインデントとする。先行する空行がそれより深い場合は拒否する。
  private static func detectBlockIndent(lines: [ScalarSlice], from start: Int) throws -> Int {
    var maxEmptySpaces = 0
    for index in start..<max(start, lines.count) {
      let line = lines[index]
      let spaces = line.prefix { $0 == " " }.count
      guard spaces < line.count else {
        maxEmptySpaces = max(maxEmptySpaces, spaces)
        continue
      }
      let lineNumber = firstFrontmatterLine + index
      if spaces == 0 {
        if line.first == "\t" {
          throw failure(.tabIndentation, "タブインデントは使用できません。", line: lineNumber)
        }
        return 0
      }
      guard maxEmptySpaces <= spaces else {
        throw failure(
          .invalidIndentation, "ブロックスカラーの先行空行が本文より深くインデントされています。", line: lineNumber)
      }
      return spaces
    }
    return 0
  }

  private static func countIndent(_ line: ScalarSlice, upTo limit: Int, lineNumber: Int) throws
    -> Int
  {
    var count = 0
    for scalar in line {
      if limit > 0, count == limit { break }
      if scalar == " " {
        count += 1
      } else if scalar == "\t" {
        throw failure(.tabIndentation, "タブインデントは使用できません。", line: lineNumber)
      } else {
        break
      }
    }
    return count
  }

  private static func decodeBlockLines(
    _ lines: [BlockLine], style: BlockStyle, chomp: BlockChomp
  ) -> String {
    guard let lastText = lines.lastIndex(where: { if case .text = $0 { true } else { false } })
    else {
      return chomp == .keep ? String(repeating: "\n", count: lines.count) : ""
    }
    let core = lines[...lastText]
    let trailingEmpty = lines.count - 1 - lastText
    let body: String
    switch style {
    case .literal:
      body = core.map { line -> String in
        switch line {
        case .empty: ""
        case .text(let value, _): value
        }
      }.joined(separator: "\n")
    case .folded:
      body = foldBlockLines(core)
    }
    switch chomp {
    case .strip: return body
    case .clip: return body + "\n"
    case .keep: return body + "\n" + String(repeating: "\n", count: trailingEmpty)
    }
  }

  /// YAML 1.2 §8.1.3 に従い、通常行間の単一改行だけを空白へ折り畳み、空行と過剰インデント行の境界の改行を保持する。
  private static func foldBlockLines(_ core: ArraySlice<BlockLine>) -> String {
    var output = ""
    var previousMoreIndented: Bool?
    var pendingEmpties = 0
    for line in core {
      guard case .text(let value, let moreIndented) = line else {
        pendingEmpties += 1
        continue
      }
      if let previous = previousMoreIndented {
        if !previous, !moreIndented {
          output += pendingEmpties == 0 ? " " : String(repeating: "\n", count: pendingEmpties)
        } else {
          output += String(repeating: "\n", count: pendingEmpties + 1)
        }
      } else if pendingEmpties > 0 {
        output += String(repeating: "\n", count: pendingEmpties)
      }
      output += value
      previousMoreIndented = moreIndented
      pendingEmpties = 0
    }
    return output
  }
}
