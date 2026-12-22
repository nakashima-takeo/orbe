import Foundation
import OrbeEditorCore

/// diff の計測の本文と区間——長い行の日本語の段落とその書き換え・字を等間隔に替えた漢字の行・ASCII の行・取り直す前の
/// 区間の列。
extension EditorDiffPerfTests {
  /// 取り直す前の区間の列——区間が 2 つ以上なら、10 個に 1 個を除いたもの（取り直すと、その区間の削除行が加わる）。1 つ
  /// なら、真ん中で 2 つに割ったもの（取り直すと、同じ削除行のまま区間の形だけが変わる）。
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

  /// 1 行がおよそ `length` 字の日本語と英数字の段落と空の行を交互に、`bytes` を超えるまで並べた本文（段落ごとに中身を変える）。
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

  /// 本文 `text`（→ `paragraphs`）の段落のうち `every` 個に 1 個の、真ん中に語を足した本文。
  static func changingParagraphs(_ text: String, every: Int) -> String {
    text.components(separatedBy: "\n").enumerated().map { index, line in
      guard index % 2 == 0, (index / 2) % every == 1 else { return line }
      let middle = line.index(line.startIndex, offsetBy: line.count / 2)
      return line[..<middle] + "（変えた所）" + line[middle...]
    }.joined(separator: "\n")
  }

  /// 本文 `text`（→ `paragraphs`）の段落のうち `every` 個に 2 個の続く段落（と、その後の空の行）を消した本文。
  static func removingParagraphs(_ text: String, every: Int) -> String {
    text.components(separatedBy: "\n").enumerated()
      .filter { index, _ in ![7, 8].contains((index / 2) % every) }
      .map(\.element).joined(separator: "\n")
  }

  /// 本文 `text`（→ `paragraphs`）の 1/4 と 3/4 の位置の段落の頭に、語 `marker` を足した本文。
  static func marking(_ text: String) -> String {
    var lines = text.components(separatedBy: "\n")
    for index in [lines.count / 4 / 2 * 2, lines.count * 3 / 4 / 2 * 2] {
      lines[index] = "marker " + lines[index]
    }
    return lines.joined(separator: "\n")
  }

  /// 行の列 `lines` の `every` 行ごとの後に、行 `added`（何番目の足した行かを受ける）を足した本文。
  static func adding(_ added: (Int) -> String, every: Int, to lines: [String]) -> String {
    lines.enumerated().flatMap { index, line in
      index % every == every - 1 ? [line, added(index / every)] : [line]
    }.joined(separator: "\n")
  }

  /// 1 行 `length` 字の漢字（1 字が 1 語になる）の行を `lines` 行並べた本文と、そのどの行も字の 2/5 を等間隔に替えた
  /// 本文。替える字の割合は、行が対になる範囲で差分が最も重くなるようにしてある。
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

  /// 長さ `length` の ASCII の行（Swift の宣言の形）を `count` 行。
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
