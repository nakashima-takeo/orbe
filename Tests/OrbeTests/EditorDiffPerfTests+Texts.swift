import Foundation
import OrbeEditorCore

extension EditorDiffPerfTests {
  static func earlierHunks(_ hunks: [LineHunk]) -> [LineHunk] {
    guard hunks.count == 1, let hunk = hunks.first else {
      return hunks.enumerated().filter { $0.offset % 10 != 9 }.map(\.element)
    }
    let (old, new) = (hunk.oldLines, hunk.newLines)
    let (oldMiddle, newMiddle) = (old.lowerBound + old.count / 2, new.lowerBound + new.count / 2)
    return [
      LineHunk(old: old.lowerBound..<oldMiddle, new: new.lowerBound..<newMiddle),
      LineHunk(old: oldMiddle..<old.upperBound, new: newMiddle..<new.upperBound),
    ]
  }

  static func earlier(_ comparison: LineComparison) -> LineComparison {
    let hunks = earlierHunks(comparison.hunks)
    var pairs = LinePairs()
    var next = hunks.startIndex
    for entry in comparison.pairs.entries {
      while next < hunks.endIndex, hunks[next].newLines.upperBound <= entry.row.new { next += 1 }
      guard next < hunks.endIndex else { break }
      guard hunks[next].newLines.contains(entry.row.new) else { continue }
      pairs.append(entry.row, comparison.pairs.spans[entry.spans])
    }
    return LineComparison(hunks: hunks, pairs: pairs)
  }

  static func paragraphs(length: Int, bytes: Int) -> String {
    let phrases = [
      "テキスト面は、行ごとの折り返しを縦の並びに載せる。", "The wrap width is the text area minus one cell. ",
      "続きの段は、行頭の空白の幅だけ字下げする。", "句読点と閉じ括弧は段の頭に来ない。",
      "`LineWrap` は字ごとの幅を足して段を分ける。", "削除行も、本文と同じ幅で段に分ける。",
    ]
    var text = ""
    var row = 0
    while text.utf8.count < bytes {
      var line = "\(row). "
      var k = row
      while line.count < length {
        line += phrases[k % phrases.count]
        k = (k * 31 + 7) % 1_000_003
      }
      text += line + "\n\n"
      row += 1
    }
    return text
  }

  static func changingParagraphs(_ text: String, every: Int) -> String {
    text.components(separatedBy: "\n").enumerated().map { index, line in
      guard index % 2 == 0, (index / 2) % every == 1 else { return line }
      let middle = line.index(line.startIndex, offsetBy: line.count / 2)
      return line[..<middle] + "（変えた所）" + line[middle...]
    }.joined(separator: "\n")
  }

  static func removingParagraphs(_ text: String, every: Int) -> String {
    text.components(separatedBy: "\n").enumerated()
      .filter { index, _ in ![7, 8].contains((index / 2) % every) }
      .map(\.element).joined(separator: "\n")
  }

  static func marking(_ text: String) -> String {
    var lines = text.components(separatedBy: "\n")
    for index in [lines.count / 4 / 2 * 2, lines.count * 3 / 4 / 2 * 2] {
      lines[index] = "marker " + lines[index]
    }
    return lines.joined(separator: "\n")
  }

  static func adding(_ added: (Int) -> String, every: Int, to lines: [String]) -> String {
    lines.enumerated().flatMap { index, line in
      index % every == every - 1 ? [line, added(index / every)] : [line]
    }.joined(separator: "\n")
  }

  static func rewrittenCharacters(lines: Int, length: Int) -> (old: String, new: String) {
    var seed: UInt64 = 7
    let character = { () -> UInt16 in
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return 0x4E00 + UInt16((seed >> 33) % 20_000)
    }
    let old = (0..<lines).map { _ in (0..<length).map { _ in character() } }
    let new = old.map { line -> [UInt16] in
      var line = line
      let count = length * 2 / 5
      for k in 0..<count { line[k * length / count] = character() }
      return line
    }
    let text = { (lines: [[UInt16]]) in
      lines.map { String(decoding: $0, as: UTF16.self) }.joined(separator: "\n")
    }
    return (text(old), text(new))
  }

  static func asciiLines(count: Int, length: Int) -> [String] {
    (0..<count).map { row in
      var line = "let row\(row) = compute(offset: \(row))"
      var k = row
      while line.count < length {
        line += " + value\(k % 97)"
        k += 1
      }
      return String(line.prefix(length))
    }
  }
}

@MainActor
struct LargeRewrite {
  let label: String
  let old: String
  let new: String

  static func all() -> [LargeRewrite] {
    let source = EditorTypingPerfTests.swiftSource(bytes: 1_000_000)
    let lines = source.components(separatedBy: "\n")
    let changing = { (isChanged: (Int) -> Bool) in
      lines.enumerated().map { isChanged($0) ? $1 + " // changed" : $1 }.joined(separator: "\n")
    }
    let kanji = { (label: String, lines: Int, length: Int, rows: Int?) in
      let texts = EditorDiffPerfTests.rewrittenCharacters(lines: lines, length: length)
      return LargeRewrite(
        label: label, old: sectioned(texts.old, every: rows), new: sectioned(texts.new, every: rows)
      )
    }
    let sections = { (label: String, words: Int, prefix: String, old: Int, new: Int) in
      let text = { (letters: Int, seed: UInt64) in
        wordLines(count: 31 * 158, words: words, prefix: prefix, letters: letters, seed: seed)
      }
      return LargeRewrite(
        label: label, old: sectioned(text(old, 7), every: 158),
        new: sectioned(text(new, 11), every: 158))
    }
    return [
      kanji("500k characters in long lines", 450, 555, nil),
      kanji("500k characters in lines at the edit bound", 200, 1_250, nil),
      kanji("500k characters in many lines", 4_900, 51, nil),
      kanji("500k characters in 158-line sections", 31 * 158, 50, 158),
      sections("500k characters of unlike words in 158-line sections", 10, "", 4, 4),
      sections("330k characters of extended short words in 158-line sections", 10, "a", 1, 2),
      sections(
        "280k characters of unlike words at the word bound in 158-line sections", 6, "", 4, 4),
      sections(
        "200k characters of extended short words at the word bound in 158-line sections", 6, "a", 1,
        2),
      LargeRewrite(label: "1MB edits near the bound", old: source, new: changing { $0 % 9 == 3 }),
      LargeRewrite(
        label: "1MB edits on every other line", old: source,
        new: changing { $0 % 2 == 1 && $0 < 9_800 }),
      LargeRewrite(label: "1MB edits over the bound", old: source, new: changing { $0 % 4 == 3 }),
      LargeRewrite(
        label: "1MB whole rewrite", old: source,
        new: lines.map { $0 + " // rewritten" }.joined(separator: "\n")),
    ]
  }

  private static func sectioned(_ text: String, every rows: Int?) -> String {
    guard let rows else { return text }
    return text.components(separatedBy: "\n").enumerated().flatMap { index, line in
      index % rows == 0 ? ["// section \(index / rows)", line] : [line]
    }.joined(separator: "\n")
  }

  private static func wordLines(
    count: Int, words: Int, prefix: String, letters: Int, seed: UInt64
  ) -> String {
    var seed = seed
    let letter = { () -> UInt16 in
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return 0x61 + UInt16((seed >> 33) % 26)
    }
    let word = {
      prefix + String(decoding: (0..<letters).map { _ in letter() }, as: UTF16.self)
    }
    return (0..<count).map { _ in (0..<words).map { _ in word() }.joined(separator: " ") }
      .joined(separator: "\n")
  }
}
