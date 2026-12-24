import Foundation

/// 編集 1 つの始まりと終わりの位置（前の終わりは編集の前の本文、後の終わりは編集の後の本文の位置）と、編集に掛かる行の付き先。
struct EditSpan: Equatable, Sendable {
  let start: TextPoint
  let oldEnd: TextPoint
  let newEnd: TextPoint
  /// 行頭から行頭までの編集（行ごとの挿入・削除）か。終わりの行の中身を変えない。
  let isRowwise: Bool
  /// 行をまたぐ編集で、始まりの行の中身を変えないか（→ `EditedRows`）。
  let keepsStartRow: Bool
  /// 行をまたぐ編集で、始まりの行が、編集の後の始まりの行に続くか。
  private let startRowStays: Bool
  /// 行をまたぐ編集で、終わりの行が、編集の後の終わりの行に続くか。
  private let endRowMoves: Bool

  /// `head`・`tail` は、行をまたぐ編集で残る、始まりの行の頭と終わりの行の終わりの字数（空白を除く）。
  ///
  /// 行は、残った字の付く行へ続く。1 つの行が 2 つに割れるときと、2 つの行が 1 つにつながるときは、残った字の多い方だけが続く
  /// （同じなら始まりの行の側）。残った字が空白だけなら続かない。始まりの行の中身が変わらない編集と、行頭から行頭までの編集
  /// では、中身の変わらない行がそのまま続く。
  init(
    start: TextPoint, oldEnd: TextPoint, newEnd: TextPoint, keepsStartRow: Bool = false,
    head: Int = 0, tail: Int = 0
  ) {
    (self.start, self.oldEnd, self.newEnd) = (start, oldEnd, newEnd)
    isRowwise = start.column == 0 && oldEnd.column == 0 && newEnd.column == 0
    self.keepsStartRow = keepsStartRow
    let isShared = start.row == oldEnd.row || start.row == newEnd.row
    startRowStays = !isRowwise && (keepsStartRow || (head > 0 && !(isShared && tail > head)))
    endRowMoves = isRowwise || (tail > 0 && !(isShared && startRowStays))
  }

  /// 編集に掛かる行 `row`（編集の前の本文の `start.row...oldEnd.row`）が続く、編集の後の行と、その行の中の置換（中身が
  /// 変わらなければ nil）。続く行が無ければ nil。
  func placement(of row: Int) -> (row: Int, columns: ColumnEdit?)? {
    let endsInStartRow = newEnd.row == start.row
    if oldEnd.row == start.row, endsInStartRow {
      return (row, ColumnEdit(old: start.column..<oldEnd.column, new: start.column..<newEnd.column))
    }
    if row == start.row, startRowStays {
      guard !keepsStartRow else { return (row, nil) }
      let end = endsInStartRow ? newEnd.column : start.column
      return (row, ColumnEdit(old: start.column..<Int.max, new: start.column..<end))
    }
    guard row == oldEnd.row, endRowMoves else { return nil }
    let head = endsInStartRow ? start.column : 0
    return (newEnd.row, ColumnEdit(old: 0..<oldEnd.column, new: head..<newEnd.column))
  }
}

/// 1 行の中の置換——桁 `old` を桁 `new` にする。行の終わりまで置き換えるなら `old` の上端は `Int.max`。
struct ColumnEdit: Equatable {
  let old: Range<Int>
  let new: Range<Int>
}

/// 編集の束からの作り方。
extension EditSpan {
  /// 編集の束 `batch`（束の前の本文 `text` の座標で、重ならない昇順）を後ろから 1 つずつ当てるときの、当てる順の編集とその位置。
  /// 編集は、変わらない先頭と末尾を落としたもの（→ `TextEdit.narrowed`）。文書と面は、どちらもこの答えで動く。後ろの編集は
  /// 前の編集の位置を動かさないので、どの位置も束の前の本文から求まる。
  static func applying(
    _ batch: [TextEdit], to text: TextRope
  ) -> [(edit: TextEdit, span: EditSpan)] {
    let edits = batch.map { $0.narrowed(replacing: text.units(in: $0.range)) }
    let rows = text.rows(
      ofAscending: edits.flatMap { edit in
        [edit.range.location, NSMaxRange(edit.range)].map { NSRange(location: $0, length: 0) }
      }
    ).map(\.lowerBound)
    let spans = edits.indices.map { index in
      EditSpan(edits[index], from: rows[2 * index], through: rows[2 * index + 1], in: text)
    }
    guard spans.contains(where: { $0.start.row != $0.oldEnd.row || $0.start.row != $0.newEnd.row })
    else { return zip(edits, spans).reversed() }
    return zip(edits, withPlacements(spans, edits, in: text)).reversed()
  }

  /// 行 `first` から行 `last` までに掛かる編集の位置。残る字は数えない。
  private init(_ edit: TextEdit, from first: Int, through last: Int, in text: TextRope) {
    let firstStart = text.lineStart(first)
    let lastStart = last == first ? firstStart : text.lineStart(last)
    let start = TextPoint(row: first, column: edit.range.location - firstStart)
    let breaks = edit.replacement.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
    let tail = edit.replacement.count - (edit.replacement.lastIndex(of: 0x0A).map { $0 + 1 } ?? 0)
    self.init(
      start: start,
      oldEnd: TextPoint(row: last, column: NSMaxRange(edit.range) - lastStart),
      newEnd: TextPoint(row: first + breaks, column: breaks == 0 ? start.column + tail : tail))
  }

  /// 位置 `spans` に、編集の前と後ろに残る字の数と、始まりの行の中身を変えないかを足す。同じ行の後ろに別の編集があれば、どちらも
  /// その編集を当てた後の行で決める（その編集が差し込んだ字は、残る字に数えない）。
  private static func withPlacements(
    _ spans: [EditSpan], _ edits: [TextEdit], in text: TextRope
  ) -> [EditSpan] {
    var heads: [Int] = []
    for (index, span) in spans.enumerated() {
      let isFirst = index == 0 || spans[index - 1].start.row != span.start.row
      let from = isFirst ? text.lineStart(span.start.row) : edits[index - 1].range.location
      let length = text.visibleLength(from..<edits[index].range.location)
      heads.append(isFirst ? length : heads[index - 1] + length)
    }
    var result = spans
    var tail = 0
    // 同じ行の後ろにある編集を当てた本文。
    var current = text
    for index in spans.indices.reversed() {
      let (span, end) = (spans[index], NSMaxRange(edits[index].range))
      if index + 1 < spans.count, spans[index + 1].start.row == span.oldEnd.row {
        let (next, edit) = (spans[index + 1], edits[index + 1])
        if next.newEnd.row != next.start.row { tail = 0 }
        tail += text.visibleLength(end..<edit.range.location)
        current.replace(edit.range, with: edit.replacement)
      } else {
        tail = text.visibleLength(end..<text.lineEnd(span.oldEnd.row))
      }
      result[index] = EditSpan(
        start: span.start, oldEnd: span.oldEnd, newEnd: span.newEnd,
        keepsStartRow: current.keepsStartRow(edits[index], start: span.start, oldEnd: span.oldEnd),
        head: heads[index], tail: tail)
    }
    return result
  }
}

extension TextRope {
  /// 区間の、空白と改行を除いた字数。
  fileprivate func visibleLength(_ range: Range<Int>) -> Int {
    units(in: NSRange(range)).reduce(0) {
      $1 == 0x20 || $1 == 0x09 || $1 == 0x0A || $1 == 0x0D ? $0 : $0 + 1
    }
  }

  /// この本文への、行の数を変える編集が、始まりの行の中身を変えないか——始まりの行の、位置から改行までの残り（行末なら、LF
  /// では空、CRLF では `\r`）について、差し込む字が「残り + 改行」で始まるか、差し込む字が空で終わりの位置の残りも同じ
  /// （行をつなぐ削除）。改行を差し込まず行もつながない編集は行を読まない。
  fileprivate func keepsStartRow(_ edit: TextEdit, start: TextPoint, oldEnd: TextPoint) -> Bool {
    let replacement = edit.replacement
    if replacement.isEmpty {
      guard oldEnd.row > start.row else { return false }
      let rest = remainder(after: edit.range.location, row: start.row)
      let end = remainder(after: NSMaxRange(edit.range), row: oldEnd.row)
      return rest.length == end.length && units(in: rest) == units(in: end)
    }
    guard replacement.contains(0x0A) else { return false }
    let rest = remainder(after: edit.range.location, row: start.row)
    guard replacement.count > rest.length, replacement[rest.length] == 0x0A else { return false }
    return units(in: rest).elementsEqual(replacement.prefix(rest.length))
  }

  /// 行 `row` の中の位置 `location` から、その行の改行の前（最終行なら本文の終わり）までの区間。
  private func remainder(after location: Int, row: Int) -> NSRange {
    let end = row + 1 < lineCount ? lineStart(row + 1) - 1 : length
    return NSRange(location: location, length: end - location)
  }
}
