import Foundation
import OrbeEditorCore

private struct ASCIIBracketDepths {
  var paren = 0
  var square = 0
  var curly = 0

  mutating func advance(_ character: Character) -> Bool {
    switch character {
    case "(": paren += 1
    case ")":
      guard paren > 0 else { return false }
      paren -= 1
    case "[": square += 1
    case "]":
      guard square > 0 else { return false }
      square -= 1
    case "{": curly += 1
    case "}":
      guard curly > 0 else { return false }
      curly -= 1
    default: break
    }
    return true
  }
}

extension HarnessMarkdownLink {
  struct FileFragmentScanner {
    let text: String
    let linkStarts: Set<String.Index>
    private var closingIndex: [String.Index: String.Index]?

    init(text: String, linkStarts: Set<String.Index>) {
      self.text = text
      self.linkStarts = linkStarts
    }

    private static let pairedClosers: [Character: Character] = [
      "（": "）", "「": "」", "『": "』", "【": "】", "〔": "〕",
      "〈": "〉", "《": "》", "［": "］", "｛": "｝", "｟": "｠",
      "｢": "｣", "＜": "＞", "“": "”", "‘": "’", "〝": "〟",
      "＂": "＂", "＇": "＇",
    ]
    private static let clauseTerminators = Set<Character>(
      "、。，．！？：；｡､）」「』】〕〉》］｝｠｣＞”’〞〟｀")
    private static let asciiTerminators: Set<Character> = ["<", ">", "\"", "`", "|", ",", ";"]

    mutating func skippedEnd(after range: Range<String.Index>) -> String.Index? {
      guard range.upperBound < text.endIndex,
        let closer = Self.pairedClosers[text[range.upperBound]]
      else { return nil }
      let endsWithSlash = text[range].hasSuffix("/")
      guard let firstClose = closing(for: range.upperBound) else {
        guard endsWithSlash, closer != text[range.upperBound] else { return nil }
        return scanUnclosedFragmentEnd(from: range.upperBound)
      }
      guard isFragmentBracket(opener: range.upperBound, close: firstClose) else { return nil }
      var committedEnd: String.Index? = endsWithSlash ? text.index(after: firstClose) : nil
      var cursor = text.index(after: firstClose)
      while let next = advanceFragment(from: cursor, committedEnd: &committedEnd) {
        cursor = next
      }
      return committedEnd
    }

    private mutating func advanceFragment(
      from cursor: String.Index, committedEnd: inout String.Index?
    ) -> String.Index? {
      guard cursor < text.endIndex else { return nil }
      if let contEnd = scanASCIIContinuation(from: cursor) {
        committedEnd = contEnd
        return contEnd
      }
      let followsSlash = committedEnd != nil && text[text.index(before: cursor)] == "/"
      if followsSlash, let nextSegment = Self.scanNonASCIISegment(in: text, from: cursor) {
        committedEnd = nextSegment
        return nextSegment
      }
      guard let chain = advanceBracketChain(from: cursor, commitFirst: followsSlash) else {
        return nil
      }
      if let committed = chain.committed { committedEnd = committed }
      guard let contEnd = scanASCIIContinuation(from: chain.end) else { return nil }
      committedEnd = contEnd
      return contEnd
    }

    private mutating func advanceBracketChain(
      from start: String.Index, commitFirst: Bool
    ) -> (end: String.Index, committed: String.Index?)? {
      guard let closer = Self.pairedClosers[text[start]] else { return nil }
      guard let firstClose = closing(for: start) else {
        guard commitFirst, closer != text[start],
          let unclosedEnd = scanUnclosedFragmentEnd(from: start)
        else { return nil }
        return (end: unclosedEnd, committed: unclosedEnd)
      }
      guard isFragmentBracket(opener: start, close: firstClose) else { return nil }
      var cursor = text.index(after: firstClose)
      let committed = commitFirst ? cursor : nil
      while cursor < text.endIndex, Self.pairedClosers[text[cursor]] != nil,
        let close = closing(for: cursor),
        isFragmentBracket(opener: cursor, close: close)
      {
        cursor = text.index(after: close)
      }
      return (end: cursor, committed: committed)
    }

    private func isFragmentBracket(opener: String.Index, close: String.Index) -> Bool {
      var index = text.index(after: opener)
      while index < close {
        if linkStarts.contains(index) || text[index].isWhitespace { return false }
        index = text.index(after: index)
      }
      return true
    }

    private mutating func closing(for openerIndex: String.Index) -> String.Index? {
      if closingIndex == nil { closingIndex = Self.buildClosingIndex(in: text) }
      return closingIndex?[openerIndex]
    }

    private static func buildClosingIndex(in text: String) -> [String.Index: String.Index] {
      var stacks: [Character: [String.Index]] = [:]
      var map: [String.Index: String.Index] = [:]
      var index = text.startIndex
      while index < text.endIndex {
        let character = text[index]
        if character == "\n" || character == "\r" {
          stacks.removeAll(keepingCapacity: true)
        } else if let closer = pairedClosers[character] {
          if closer == character, let opener = stacks[character]?.popLast() {
            map[opener] = index
          } else {
            stacks[closer, default: []].append(index)
          }
        } else if let opener = stacks[character]?.popLast() {
          map[opener] = index
        }
        index = text.index(after: index)
      }
      return map
    }

    private func scanASCIIContinuation(from start: String.Index) -> String.Index? {
      guard start < text.endIndex, !linkStarts.contains(start) else { return nil }
      let first = text[start]
      guard first == "/" || first == "." else { return nil }
      if first == "." {
        let second = text.index(after: start)
        if second < text.endIndex, "([{".contains(text[second]) { return nil }
      }
      var cursor = start
      var depths = ASCIIBracketDepths()
      while cursor < text.endIndex, !linkStarts.contains(cursor) {
        let character = text[cursor]
        guard character.isASCII, !character.isWhitespace,
          !Self.asciiTerminators.contains(character),
          depths.advance(character)
        else { break }
        cursor = text.index(after: cursor)
      }
      let trimmed = LinkDetector.trimmingTrailingPunctuation(text[start..<cursor])
      return trimmed.isEmpty ? nil : trimmed.endIndex
    }

    private func scanUnclosedFragmentEnd(from start: String.Index) -> String.Index? {
      var cursor = text.index(after: start)
      var hasSlash = false
      while cursor < text.endIndex, !linkStarts.contains(cursor) {
        let character = text[cursor]
        if character.isWhitespace || Self.asciiTerminators.contains(character)
          || Self.clauseTerminators.contains(character)
        {
          break
        }
        if character == "/" { hasSlash = true }
        cursor = text.index(after: cursor)
      }
      return hasSlash ? cursor : nil
    }

    private static func scanNonASCIISegment(
      in text: String, from start: String.Index
    ) -> String.Index? {
      var cursor = start
      while cursor < text.endIndex {
        let character = text[cursor]
        guard !character.isASCII, !character.isWhitespace,
          pairedClosers[character] == nil, !clauseTerminators.contains(character)
        else { break }
        cursor = text.index(after: cursor)
      }
      guard cursor > start, cursor < text.endIndex else { return nil }
      let next = text[cursor]
      guard next == "/" || pairedClosers[next] != nil else { return nil }
      return cursor
    }
  }
}
