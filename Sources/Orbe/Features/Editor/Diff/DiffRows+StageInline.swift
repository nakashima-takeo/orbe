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
        appendPairs(
          map.part(old: old, new: new), style: styles.modified, showsOldNumber: source == 0,
          state: &state, spans: &spans)
      case .remainder(let rest):
        let part = map.part(old: rest.oldLines, new: rest.newLines)
        appendRemoved(
          part, style: styles.removed, source: source, state: &state, insertions: &insertions)
        appendAdded(part, style: styles.added, state: &state, spans: &spans)
      }
    }
  }

  private mutating func appendPairs(
    _ map: DiffRows.StageHunkMap, style: Int, showsOldNumber: Bool,
    state: inout DiffRows.StageHunkState, spans: inout DiffRows.SpanWriter
  ) {
    let valid = max(map.valid.validOld(map.oldModel).count, map.valid.validNew(map.newModel).count)
    for k in stateChanges(in: map.newDisplay.count, valid: valid, state) {
      let row = inlineRowState(
        map.row(old: map.oldModel.lowerBound + k, new: map.newModel.lowerBound + k),
        bucket: map.bucket, state: &state)
      spans.emit(
        map.newDisplay.lowerBound + k, style: style,
        otherNumber: showsOldNumber ? map.oldDisplay.lowerBound + k + 1 : nil,
        override: row.override, gutter: row.gutter)
    }
  }

  private mutating func appendRemoved(
    _ map: DiffRows.StageHunkMap, style: Int, source: Int, state: inout DiffRows.StageHunkState,
    insertions: inout DiffRows.InsertionWriter
  ) {
    var removed: [InsertedLine] = []
    removed.reserveCapacity(map.oldDisplay.count)
    for k in 0..<map.oldDisplay.count {
      let row = inlineRowState(
        map.row(old: map.oldModel.lowerBound + k), bucket: map.bucket, state: &state)
      removed.append(
        InsertedLine(
          line: map.oldDisplay.lowerBound + k, source: source, showsNumber: source == 0,
          style: style, override: row.override, gutterFill: row.gutter.fill,
          gutterButtons: row.gutter.buttons, numberSelectGroup: row.gutter.selectGroup))
    }
    insertions.appendLines(at: map.newDisplay.lowerBound, removed)
  }

  private mutating func appendAdded(
    _ map: DiffRows.StageHunkMap, style: Int, state: inout DiffRows.StageHunkState,
    spans: inout DiffRows.SpanWriter
  ) {
    let valid = map.valid.validNew(map.newModel).count
    for k in stateChanges(in: map.newDisplay.count, valid: valid, state) {
      let row = inlineRowState(
        map.row(new: map.newModel.lowerBound + k), bucket: map.bucket, state: &state)
      spans.emit(
        map.newDisplay.lowerBound + k, style: style, override: row.override, gutter: row.gutter)
    }
  }

  /// 続く文書行 `count` 行のうち、状態の変わりうる行——選択と交差すれば全部の行、しなければ有効な行と無効な行のそれぞれの
  /// 先頭（高々 2 つ。有効な行は先頭から `valid` 行）。
  private func stateChanges(
    in count: Int, valid: Int, _ state: DiffRows.StageHunkState
  ) -> [Int] {
    state.intersects ? Array(0..<count) : [0, valid].filter { $0 < count }
  }
}
