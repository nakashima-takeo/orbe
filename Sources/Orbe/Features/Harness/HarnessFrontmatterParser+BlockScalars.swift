import Foundation

extension HarnessFrontmatterParser {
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

  static func parseBlockScalar(
    header: Substring, lines: [String], from start: Int, startLine: Int
  ) throws -> (String, Int) {
    let parsedHeader = try parseBlockHeader(header, lineNumber: startLine + start - 1)
    let collected = try collectBlockLines(
      explicitIndent: parsedHeader.explicitIndent,
      lines: lines,
      from: start,
      startLine: startLine
    )
    let decoded = decodeBlockLines(
      collected.lines, style: parsedHeader.style, chomp: parsedHeader.chomp)
    if HarnessCatalogIdentifier.containsForbiddenScalarCharacter(decoded) {
      throw ParseFailure(
        diagnostic: .error(
          .forbiddenCharacter, "禁止された制御文字が含まれています。", line: startLine + start - 1))
    }
    return (decoded, collected.nextIndex)
  }

  private static func parseBlockHeader(_ header: Substring, lineNumber: Int) throws -> BlockHeader {
    let style: BlockStyle = header.first == "|" ? .literal : .folded
    var chomp: BlockChomp?
    var explicitIndent: Int?
    var index = header.index(after: header.startIndex)

    while index < header.endIndex {
      let ch = header[index]
      if ch == " " || ch == "\t" {
        try verifyTrailingComment(header[index...], lineNumber: lineNumber)
        break
      }
      if ch == "-" || ch == "+" {
        guard chomp == nil else {
          throw ParseFailure(
            diagnostic: .error(.invalidSyntax, "ブロックスカラーの chomp 指定が重複しています。", line: lineNumber))
        }
        chomp = ch == "-" ? .strip : .keep
      } else if ch.isASCII, ch >= "1", ch <= "9" {
        guard explicitIndent == nil, let digit = ch.wholeNumberValue else {
          throw ParseFailure(
            diagnostic: .error(.invalidSyntax, "ブロックスカラーのインデント指定が不正です。", line: lineNumber))
        }
        explicitIndent = digit
      } else {
        throw ParseFailure(
          diagnostic: .error(.invalidSyntax, "ブロックスカラーのヘッダが不正です。", line: lineNumber))
      }
      index = header.index(after: index)
    }
    return BlockHeader(style: style, chomp: chomp ?? .clip, explicitIndent: explicitIndent)
  }

  private struct CollectedBlock {
    let lines: [BlockLine]
    let nextIndex: Int
  }

  private static func collectBlockLines(
    explicitIndent: Int?, lines: [String], from start: Int, startLine: Int
  ) throws -> CollectedBlock {
    let indent: Int
    if let explicitIndent {
      indent = explicitIndent
    } else {
      indent = try detectBlockIndent(lines: lines, from: start, startLine: startLine)
    }

    var collected: [BlockLine] = []
    var index = start
    while index < lines.count {
      let line = lines[index]
      let lineNumber = startLine + index
      let spaceCount = try countIndentSpaces(line, upTo: indent, lineNumber: lineNumber)
      let isAllSpaces = isOnlyASCIISpaces(line)

      if indent == 0 {
        if isAllSpaces {
          collected.append(.empty)
          index += 1
          continue
        }
        break
      }

      if spaceCount < indent {
        if isAllSpaces {
          collected.append(.empty)
          index += 1
          continue
        }
        break
      }

      let content = String(line.dropFirst(indent))
      if content.isEmpty {
        collected.append(.empty)
      } else {
        let moreIndented = content.first == " " || content.first == "\t"
        collected.append(.text(content, moreIndented: moreIndented))
      }
      index += 1
    }
    return CollectedBlock(lines: collected, nextIndex: index)
  }

  private static func detectBlockIndent(
    lines: [String], from start: Int, startLine: Int
  ) throws -> Int {
    var maxEmptySpaces = 0
    var index = start
    while index < lines.count {
      let line = lines[index]
      let lineNumber = startLine + index
      let spaces = try countLeadingSpaces(line, lineNumber: lineNumber)
      if spaces == line.unicodeScalars.count {
        maxEmptySpaces = max(maxEmptySpaces, spaces)
        index += 1
        continue
      }
      if spaces == 0 { return 0 }
      guard maxEmptySpaces <= spaces else {
        throw ParseFailure(
          diagnostic: .error(
            .invalidIndentation, "ブロックスカラーの先行空行が本文より深くインデントされています。", line: lineNumber))
      }
      return spaces
    }
    return 0
  }

  private static func countIndentSpaces(
    _ line: String, upTo limit: Int, lineNumber: Int
  ) throws -> Int {
    var count = 0
    for scalar in line.unicodeScalars {
      if limit > 0, count == limit { break }
      if scalar == " " {
        count += 1
      } else if scalar == "\t" {
        throw ParseFailure(
          diagnostic: .error(.tabIndentation, "タブインデントは使用できません。", line: lineNumber))
      } else {
        break
      }
    }
    return count
  }

  private static func isOnlyASCIISpaces(_ line: String) -> Bool {
    line.unicodeScalars.allSatisfy { $0 == " " }
  }

  private static func decodeBlockLines(
    _ lines: [BlockLine], style: BlockStyle, chomp: BlockChomp
  ) -> String {
    guard let lastTextIndex = lines.lastIndex(where: isTextLine) else {
      return chomp == .keep ? String(repeating: "\n", count: lines.count) : ""
    }
    let core = lines[...lastTextIndex]
    let trailingEmpty = lines.count - 1 - lastTextIndex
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

  /// YAML 1.2 §8.1.3 に従い、通常行間の単一改行のみ空白へ折り畳み、空行・過剰インデント行境界の改行を保持する。
  private static func foldBlockLines(_ core: ArraySlice<BlockLine>) -> String {
    var output = ""
    var previousMoreIndented: Bool?
    var pendingEmpties = 0

    for line in core {
      switch line {
      case .empty:
        pendingEmpties += 1
      case .text(let value, let moreIndented):
        if let prevMore = previousMoreIndented {
          if !prevMore, !moreIndented {
            if pendingEmpties == 0 {
              output.append(" ")
            } else {
              output.append(String(repeating: "\n", count: pendingEmpties))
            }
          } else {
            output.append(String(repeating: "\n", count: pendingEmpties + 1))
          }
        } else if pendingEmpties > 0 {
          output.append(String(repeating: "\n", count: pendingEmpties))
        }
        output.append(value)
        previousMoreIndented = moreIndented
        pendingEmpties = 0
      }
    }
    return output
  }

  private static func isTextLine(_ line: BlockLine) -> Bool {
    if case .text = line { return true }
    return false
  }
}
