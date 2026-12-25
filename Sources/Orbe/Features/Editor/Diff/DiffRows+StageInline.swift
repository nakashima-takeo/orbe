import OrbeEditorCore

/// 操作ガター付きのインラインの、ハンク 1 つの積み方（2 層・3 層の重なりの外・重なりの下段が共有する）。
extension DiffRows.StageGutterBuilder {
  /// インライン 1 ハンク（余りの区間の `old` は差し込み、`new` と、対の行は文書行）を積む。
  mutating func appendInlineHunk(
    _ map: DiffRows.StageHunkMap, styles: DiffRows.RowStyles, source: Int,
    insertions: inout DiffRows.InsertionWriter, spans: inout DiffRows.SpanWriter
  ) {
    var state = beginHunk(map)
    for block in map.blocks {
      switch block {
      case .pairs(let old, let new):
        appendDocumentRows(
          DocumentRows(old: old, new: new, style: styles.modified, showsOldNumber: source == 0),
          of: map, state: &state, spans: &spans)
      case .remainder(let rest):
        let removed = removedLines(
          rest.oldLines, of: map, style: styles.removed, source: source, state: &state)
        insertions.appendLines(at: map.newDisplay(of: rest.newLines.lowerBound), removed)
        appendDocumentRows(
          DocumentRows(old: nil, new: rest.newLines, style: styles.added, showsOldNumber: false),
          of: map, state: &state, spans: &spans)
      }
    }
  }

  /// 続く文書行（版行番号）——対の行か、追加の行（古い側の行が無い）。
  private struct DocumentRows {
    let old: Range<Int>?
    let new: Range<Int>
    let style: Int
    let showsOldNumber: Bool
  }

  private mutating func appendDocumentRows(
    _ rows: DocumentRows, of map: DiffRows.StageHunkMap, state: inout DiffRows.StageHunkState,
    spans: inout DiffRows.SpanWriter
  ) {
    let valid = max(
      rows.old.map { map.valid.validOld($0).count } ?? 0, map.valid.validNew(rows.new).count)
    var k = 0
    while k < rows.new.count {
      let (old, new) = (rows.old.map { $0.lowerBound + k }, rows.new.lowerBound + k)
      let row = inlineRowState(map.row(old: old, new: new), bucket: map.bucket, state: &state)
      spans.emit(
        map.newDisplay(of: new), style: rows.style,
        otherNumber: rows.showsOldNumber ? old.map { map.oldDisplay(of: $0) + 1 } : nil,
        override: row.override, gutter: row.gutter)
      k = state.nextChange(after: k, in: rows.new.count, valid: valid)
    }
  }

  private mutating func removedLines(
    _ lines: Range<Int>, of map: DiffRows.StageHunkMap, style: Int, source: Int,
    state: inout DiffRows.StageHunkState
  ) -> [InsertedLine] {
    lines.map { line in
      let row = inlineRowState(map.row(old: line), bucket: map.bucket, state: &state)
      return InsertedLine(
        line: map.oldDisplay(of: line), source: source, showsNumber: source == 0, style: style,
        override: row.override, gutterFill: row.gutter.fill, gutterButtons: row.gutter.buttons,
        numberSelectGroup: row.gutter.selectGroup)
    }
  }
}

extension DiffRows.StageHunkState {
  /// 続く文書行 `count` 行（有効な行は先頭から `valid` 行）で、行 `k` の後の、状態の変わりうる最初の行（無ければ `count`）——
  /// 選択と交差すれば次の行、しなければ無効な行の先頭。
  fileprivate func nextChange(after k: Int, in count: Int, valid: Int) -> Int {
    if intersects { return k + 1 }
    return k < valid ? min(valid, count) : count
  }
}
