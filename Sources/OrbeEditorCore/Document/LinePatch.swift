import Foundation

/// 行単位パッチ合成の純粋関数。2 つの本文（作業ツリー姿）と 0 始まりの `LineDiff` 座標による行選択から、
/// 選んだ変更行だけを適用（`.forward`）または取り消し（`.reverse`）した目標の本文を合成する。両側の行の対応は、diff の画面と
/// 同じ比べ（`LineComparison.Purpose.diff`）で決める。
public enum LinePatch {
  /// ファイル 1 版の存在と本文。
  public enum Content: Equatable, Sendable {
    case absent
    case present(String)
  }

  /// 0 始まりの `LineDiff` 座標による選択行（未変更行が含まれていても合成時に除外される）。
  public struct Selection: Equatable, Sendable {
    public let oldLines: Set<Int>
    public let newLines: Set<Int>

    public init(oldLines: Set<Int> = [], newLines: Set<Int> = []) {
      self.oldLines = oldLines
      self.newLines = newLines
    }

    public static func hunk(_ hunk: LineHunk) -> Selection {
      Selection(oldLines: Set(hunk.oldLines), newLines: Set(hunk.newLines))
    }
  }

  /// 合成の向き。
  public enum Direction: Equatable, Sendable {
    /// `old` に選んだ変更だけを適用した姿（ステージ）。
    case forward
    /// `new` から選んだ変更だけを取り消した姿（解除・破棄）。
    case reverse
  }

  /// 合成結果。
  public struct Result: Equatable, Sendable {
    public let content: Content
    /// 合成結果が基準側（`.forward` は `old`、`.reverse` は `new`）と UTF-8 バイト列で異なるか。
    public let changed: Bool

    public init(content: Content, changed: Bool) {
      self.content = content
      self.changed = changed
    }
  }

  public static func apply(
    old: Content,
    new: Content,
    selection: Selection,
    direction: Direction
  ) -> Result {
    let base = direction == .forward ? old : new
    let output: Content
    switch (old, new) {
    case (.absent, .absent):
      output = .absent
    case (.absent, .present(let newText)):
      output = applyOneSided(
        text: newText, selected: selection.newLines, keepSelected: direction == .forward)
    case (.present(let oldText), .absent):
      output = applyOneSided(
        text: oldText, selected: selection.oldLines, keepSelected: direction == .reverse)
    case (.present(let oldText), .present(let newText)):
      output = applyBothPresent(
        oldText: oldText, newText: newText, selection: selection, direction: direction)
    }
    return Result(content: output, changed: !bytesEqual(output, base))
  }

  private struct Token {
    let text: String
    /// 元の本文でこのトークンの直後に `\n` が続いていたか。
    let hadNewline: Bool
  }

  private static let lf: UInt8 = 0x0A
  private static let cr: UInt8 = 0x0D

  /// Unicode 正準等価ではなく UTF-8 バイト列の厳密一致（NFC と NFD を区別）。
  private static func bytesEqual(_ lhs: Content, _ rhs: Content) -> Bool {
    switch (lhs, rhs) {
    case (.absent, .absent):
      return true
    case (.present(let a), .present(let b)):
      return a.utf8Equals(b)
    default:
      return false
    }
  }

  /// 片側不在（`.absent` ↔ `.present`）。実在側を改行終端付きの実体行で扱い、末尾の空行センチネルを含めない。
  private static func applyOneSided(
    text: String, selected: Set<Int>, keepSelected: Bool
  ) -> Content {
    if text.isEmpty {
      let chosen = selected.contains(0)
      let keep = keepSelected ? chosen : !chosen
      return keep ? .present("") : .absent
    }
    let lines = splitPhysicalLines(text)
    var kept: [String] = []
    kept.reserveCapacity(lines.count)
    for (index, line) in lines.enumerated() {
      let chosen = selected.contains(index)
      if keepSelected ? chosen : !chosen {
        kept.append(line)
      }
    }
    return kept.isEmpty ? .absent : .present(kept.joined())
  }

  private static func applyBothPresent(
    oldText: String,
    newText: String,
    selection: Selection,
    direction: Direction
  ) -> Content {
    let base: Content = .present(direction == .forward ? oldText : newText)
    if oldText.utf8Equals(newText) { return base }
    if oldText.isEmpty {
      return .present(
        applyAgainstEmpty(
          nonEmpty: newText, selected: selection.newLines, keepSelected: direction == .forward))
    }
    if newText.isEmpty {
      return .present(
        applyAgainstEmpty(
          nonEmpty: oldText, selected: selection.oldLines, keepSelected: direction == .reverse))
    }
    let correspondence = LineCorrespondence(
      LineComparison(base: oldText, current: TextRope(newText), for: .diff))
    guard !correspondence.hunks.isEmpty else { return base }
    let tokens = synthesizeTokens(
      oldText: oldText, newText: newText, correspondence, selection: selection,
      direction: direction)
    return .present(
      joinTokens(
        tokens, allowBareCR: oldText.utf8.last == cr || newText.utf8.last == cr))
  }

  /// 空ファイルとの差分（`LineDiff.againstEmpty` の 3 ケースに対応）。
  private static func applyAgainstEmpty(
    nonEmpty: String, selected: Set<Int>, keepSelected: Bool
  ) -> String {
    let tokens = splitByLF(nonEmpty)
    var out: [Token] = []
    out.reserveCapacity(tokens.count)
    let firstIsLF = nonEmpty.utf8.first == lf
    let lastIsLF = nonEmpty.utf8.last == lf
    if firstIsLF {
      out.append(tokens[0])
      for index in 1..<tokens.count {
        let chosen = selected.contains(index)
        if keepSelected ? chosen : !chosen { out.append(tokens[index]) }
      }
    } else if lastIsLF {
      for index in 0..<(tokens.count - 1) {
        let chosen = selected.contains(index)
        if keepSelected ? chosen : !chosen { out.append(tokens[index]) }
      }
      out.append(tokens[tokens.count - 1])
    } else {
      for index in 0..<tokens.count {
        let chosen = selected.contains(index)
        if keepSelected ? chosen : !chosen { out.append(tokens[index]) }
      }
    }
    return joinTokens(out, allowBareCR: nonEmpty.utf8.last == cr)
  }

  /// 残す行のトークンの列。変更区間の中は、対の行と残りの行を画面のインラインの並びと同じ順に出す。
  private static func synthesizeTokens(
    oldText: String,
    newText: String,
    _ correspondence: LineCorrespondence,
    selection: Selection,
    direction: Direction
  ) -> [Token] {
    let oldTokens = splitByLF(oldText)
    let newTokens = splitByLF(newText)
    let keepsOld = { selection.oldLines.contains($0) == (direction == .reverse) }
    let keepsNew = { selection.newLines.contains($0) == (direction == .forward) }
    // `old` の末尾改行センチネルは、同じハンクの `new` 行の後へ置き、末尾改行の位置を保つ。
    let sentinel = oldText.utf8.last == lf ? oldTokens.count - 1 : nil
    var out: [Token] = []
    out.reserveCapacity(max(oldTokens.count, newTokens.count))
    func append(old: Range<Int>, new: Range<Int>) {
      for index in old where index != sentinel && keepsOld(index) { out.append(oldTokens[index]) }
      for index in new where keepsNew(index) { out.append(newTokens[index]) }
    }
    var cursor = 0
    for blocks in correspondence.changes {
      let hunk = blocks.hunk
      out.append(contentsOf: oldTokens[cursor..<hunk.oldLines.lowerBound])
      for block in blocks {
        switch block {
        case .pairs(let old, let new):
          for (old, new) in zip(old, new) { append(old: old..<old + 1, new: new..<new + 1) }
        case .remainder(let rest):
          append(old: rest.oldLines, new: rest.newLines)
        }
      }
      if let sentinel, hunk.oldLines.contains(sentinel), keepsOld(sentinel) {
        out.append(oldTokens[sentinel])
      }
      cursor = hunk.oldLines.upperBound
    }
    out.append(contentsOf: oldTokens[cursor...])
    return out
  }

  /// トークン列を `\n` で結合する。元入力がいずれも裸 `\r` 終端でなく、最終トークンが元改行ありかつ `\r` 終端なら
  /// 末尾に空トークンを 1 つ補って `\r\n` を完結させる。
  private static func joinTokens(_ tokens: [Token], allowBareCR: Bool) -> String {
    guard !tokens.isEmpty else { return "" }
    var parts = tokens.map(\.text)
    if !allowBareCR, let last = tokens.last, last.hadNewline, last.text.utf8.last == cr {
      parts.append("")
    }
    return parts.joined(separator: "\n")
  }

  /// `\n` の直後で実体行へ分割する（各行は元の `\n` または `\r\n` を末尾に保つ）。空文字列は空配列。
  private static func splitPhysicalLines(_ text: String) -> [String] {
    guard !text.isEmpty else { return [] }
    let utf8 = text.utf8
    var result: [String] = []
    var start = utf8.startIndex
    var index = start
    while index < utf8.endIndex {
      if utf8[index] == lf {
        let next = utf8.index(after: index)
        result.append(String(bytes: utf8[start..<next], encoding: .utf8) ?? "")
        start = next
        index = next
      } else {
        index = utf8.index(after: index)
      }
    }
    if start < utf8.endIndex {
      result.append(String(bytes: utf8[start..<utf8.endIndex], encoding: .utf8) ?? "")
    }
    return result
  }

  /// `\n` でトークン列へ分割し、各トークンに直後が `\n` だったかを付与する（`LineDiff` と同じ行配列）。
  private static func splitByLF(_ text: String) -> [Token] {
    let utf8 = text.utf8
    var result: [Token] = []
    var start = utf8.startIndex
    var index = start
    while index < utf8.endIndex {
      if utf8[index] == lf {
        result.append(
          Token(
            text: String(bytes: utf8[start..<index], encoding: .utf8) ?? "", hadNewline: true))
        let next = utf8.index(after: index)
        start = next
        index = next
      } else {
        index = utf8.index(after: index)
      }
    }
    result.append(
      Token(
        text: String(bytes: utf8[start..<utf8.endIndex], encoding: .utf8) ?? "",
        hadNewline: false))
    return result
  }
}
