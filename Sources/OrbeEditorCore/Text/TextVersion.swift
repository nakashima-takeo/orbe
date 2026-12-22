import Foundation

/// 本文の中の位置を行と桁（UTF-16）で表したもの。
public struct TextPoint: Equatable, Sendable {
  public let row: Int
  public let column: Int

  public init(row: Int, column: Int) {
    self.row = row
    self.column = column
  }
}

/// 編集が中身を変えた行の範囲（0 始まり、半開）。編集の前の本文では `start..<oldEnd`、後の本文では `start..<newEnd`
/// で、範囲の外の行は両側で中身が同じ（前の `oldEnd` 以降の行と、後の `newEnd` 以降の行が 1 対 1 で並ぶ）。
public struct EditedRows: Equatable, Sendable {
  public let start: Int
  public let oldEnd: Int
  public let newEnd: Int

  /// 編集の位置 `span` から。終わりの行は `isRowwise` なら、始まりの行は `keepsStartRow` なら、範囲に入れない。
  init(_ span: EditSpan) {
    guard !span.isRowwise else {
      (start, oldEnd, newEnd) = (span.start.row, span.oldEnd.row, span.newEnd.row)
      return
    }
    start = span.keepsStartRow ? span.start.row + 1 : span.start.row
    oldEnd = span.oldEnd.row + 1
    newEnd = span.newEnd.row + 1
  }
}

/// 版を 1 つ進めた編集。行と桁は tree-sitter の編集に、中身を変えた行（`rows`）はハンクのずらしに使う（どちらも編集の
/// 時点の本文でしか出せない）。
public struct VersionedEdit: Sendable {
  /// この編集の後の版。
  public let version: Int
  public let edit: TextEdit
  /// 編集の位置と、掛かる行の付き先。
  let span: EditSpan

  public var start: TextPoint { span.start }
  /// 置き換える前の区間の終わり（編集の前の本文）。
  public var oldEnd: TextPoint { span.oldEnd }
  /// 置き換えた区間の終わり（編集の後の本文）。
  public var newEnd: TextPoint { span.newEnd }
  /// 中身を変えた行。
  public var rows: EditedRows { EditedRows(span) }

  /// 行の数を変える編集か。行の数を変えない編集はハンクを変えない（→ `track`）。
  var shiftsLines: Bool { rows.newEnd != rows.oldEnd }

  /// 当てた順の編集の列（どれもその直前の本文の座標）で、最初の編集の前の本文に対するハンク（`LineDiff` の出力と同じ形）を、
  /// 最後の編集の後の本文に対する同じ形のハンクへ写す。行の数を変える編集ごとに、変えた行を区間に入れ、それと重なる・接する
  /// 区間と 1 つにつなぎ（最小とは限らない）、後ろの区間を行の増減ぶんずらす。行の数を変えない編集は区間を変えない（区間の
  /// 外の行の中身は、裏の結果が届くまで底と違いうる）。
  ///
  /// `entered` は、編集の始まりか終わりの行として新しく区間に入った行の、古い側の行との対（新しい側は、その編集の直前の本文の
  /// 行）と、その編集の `edits` の中の順番。当てた順の、行の昇順に並ぶ。編集の後に中身が残りうるのは、この 2 行だけ。
  ///
  /// 区間の列を「今の編集より前」と「掛かる・後ろ」に分けて持ち、後ろのずれはまとめて足すので、手間は編集の数と、続く編集の
  /// 間にある区間の数の和に比例する（束は後ろから当てた並びなので、カーソルが多い打鍵でも区間を 1 回なめるだけ）。
  static func track(
    _ hunks: [LineHunk], through edits: some Sequence<Self>
  ) -> (hunks: [LineHunk], entered: [(edit: Int, row: LinePair)]) {
    var front = hunks
    var entered: [(edit: Int, row: LinePair)] = []
    // 逆順（配列の末尾が、本文の中で最も前の区間）。新しい側は `shift` を足した位置。
    var back: [LineHunk] = []
    var shift = 0
    for (index, edit) in edits.enumerated() {
      guard edit.shiftsLines else { continue }
      let rows = edit.rows
      let delta = rows.newEnd - rows.oldEnd
      while let top = back.last, top.newLines.upperBound + shift < rows.start {
        front.append(top.shifted(by: shift))
        back.removeLast()
      }
      while let last = front.last, last.newLines.upperBound >= rows.start {
        back.append(last.shifted(by: -shift))
        front.removeLast()
      }
      // 区間の外の行の、古い側の行 − 新しい側の行。
      let offset = front.last.map { $0.oldLines.upperBound - $0.newLines.upperBound } ?? 0
      let (start, end) = (edit.start.row, edit.oldEnd.row)
      for row in start == end ? [start] : [start, end] where rows.start..<rows.oldEnd ~= row {
        let following = back.reversed().lazy.map { $0.shifted(by: shift) }
        guard let old = oldLine(of: row, offset: offset, following) else { continue }
        entered.append((index, LinePair(old: old, new: row)))
      }
      var new = rows.start..<rows.oldEnd
      var old = (rows.start + offset)..<(rows.oldEnd + offset)
      if let top = back.last, top.newLines.lowerBound + shift <= rows.oldEnd {
        let first = top.shifted(by: shift)
        var last = first
        while let top = back.last, top.newLines.lowerBound + shift <= rows.oldEnd {
          last = top.shifted(by: shift)
          back.removeLast()
        }
        let lower = first.newLines.lowerBound <= rows.start
        let upper = last.newLines.upperBound >= rows.oldEnd
        let after = last.oldLines.upperBound - last.newLines.upperBound
        let newStart = lower ? first.newLines.lowerBound : rows.start
        let oldStart = lower ? first.oldLines.lowerBound : old.lowerBound
        new = newStart..<(upper ? last.newLines.upperBound : rows.oldEnd)
        old = oldStart..<(upper ? last.oldLines.upperBound : rows.oldEnd + after)
      }
      shift += delta
      let edited = new.lowerBound..<(new.upperBound + delta)
      if !old.isEmpty || !edited.isEmpty {
        back.append(LineHunk(old: old, new: edited).shifted(by: -shift))
      }
    }
    return (front + back.reversed().map { $0.shifted(by: shift) }, entered)
  }

  /// 新しい側の行 `row` と同じ中身の、古い側の行（区間に入っている行なら nil）。`hunks` は `row` の前に在りうる区間からの昇順の
  /// 列で、`offset` はその列より前の、区間の外の行の（古い側 − 新しい側）。
  private static func oldLine(
    of row: Int, offset: Int, _ hunks: some Sequence<LineHunk>
  ) -> Int? {
    var offset = offset
    for hunk in hunks {
      guard hunk.newLines.lowerBound <= row else { break }
      if hunk.newLines.contains(row) { return nil }
      offset = hunk.oldLines.upperBound - hunk.newLines.upperBound
    }
    return row + offset
  }
}

extension LineHunk {
  fileprivate func shifted(by delta: Int) -> LineHunk {
    LineHunk(oldStart: oldStart, oldCount: oldCount, newStart: newStart + delta, newCount: newCount)
  }
}

/// 本文の版と、裏の結果を今の版まで写すための編集の記録。どの版までの記録を捨てるかは、持つ側が決める
/// （→ `discard(through:)`）。
struct EditLog: Sendable {
  /// 今の版（編集 1 回で 1 進む）。
  private(set) var version = 0
  /// 版 `version - edits.count + 1 ... version` の編集。
  private var edits: [VersionedEdit] = []

  /// 本文の `span` に当てる編集を、次の版として足す。
  mutating func append(_ edit: TextEdit, at span: EditSpan) -> VersionedEdit {
    version += 1
    let record = VersionedEdit(version: version, edit: edit, span: span)
    edits.append(record)
    return record
  }

  /// 版 `version` より後ろの編集。記録を既に捨てた版なら nil（その版の結果は写せない）。
  func edits(since version: Int) -> ArraySlice<VersionedEdit>? {
    let oldest = self.version - edits.count
    guard version >= oldest, version <= self.version else { return nil }
    return edits[(version - oldest)...]
  }

  /// 版 `version` までの編集を捨てる（その版より古い結果をもう待たない）。
  mutating func discard(through version: Int) {
    let oldest = self.version - edits.count
    let count = min(max(0, version - oldest), edits.count)
    edits.removeFirst(count)
  }
}
