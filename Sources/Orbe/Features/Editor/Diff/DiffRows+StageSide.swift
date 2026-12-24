import OrbeEditorCore

/// 並列の、ハンク 1 つの積み方（2 層・3 層の重なりの外・重なりの上段と下段が共有する）。
extension DiffRows.StageGutterBuilder {
  /// 並列 1 ハンクを、まとまり（→ `LineCorrespondence.Block`）ごとに積む。`leftAs`・`rightAs` は、左右の行の置き方。
  mutating func appendSideHunk(
    _ map: DiffRows.StageHunkMap, styles: DiffRows.RowStyles,
    leftAs: DiffRows.SidePlacement = .document, rightAs: DiffRows.SidePlacement = .document,
    left: inout DiffRows.SideWriter, right: inout DiffRows.SideWriter
  ) {
    var state = beginHunk(map)
    for block in map.blocks {
      let (old, new) = (block.lines.oldLines, block.lines.newLines)
      let (validOld, validNew) = (map.valid.validOld(old).count, map.valid.validNew(new).count)
      let rows = max(old.count, new.count)
      var k = 0
      while k < rows {
        // 状態の同じ段はまとめて積む。選択と交われば、1 段ずつ。
        let next =
          state.intersects
          ? k + 1
          : min(
            Self.nextChange(after: k, lines: old.count, valid: validOld, rows: rows),
            Self.nextChange(after: k, lines: new.count, valid: validNew, rows: rows))
        let oldLine = k < old.count ? old.lowerBound + k : nil
        let newLine = k < new.count ? new.lowerBound + k : nil
        let row = sideRowState(old: oldLine, new: newLine, of: map, state: &state)
        left.append(
          DiffRows.SideRun(
            line: oldLine.map(map.oldDisplay(of:)), count: next - k,
            style: oldLine == nil ? styles.pad : styles.removed,
            blockEnd: map.oldDisplay(of: old.upperBound)),
          as: leftAs, row.left)
        right.append(
          DiffRows.SideRun(
            line: newLine.map(map.newDisplay(of:)), count: next - k,
            style: newLine == nil ? styles.pad : styles.added,
            blockEnd: map.newDisplay(of: new.upperBound)),
          as: rightAs, row.right)
        k = next
      }
    }
  }

  /// 段が `rows` 段で、片側の行が `lines` 行（操作できる行は先頭から `valid` 行）のまとまりについて、段 `k` の後で、その側の状態が
  /// 最初に変わる段（無ければ `rows`）。
  private static func nextChange(after k: Int, lines: Int, valid: Int, rows: Int) -> Int {
    k < valid ? valid : k < lines ? lines : rows
  }
}

extension DiffRows {
  /// 並列の片側の、ハンクの行の置き方。
  enum SidePlacement {
    /// 面の文書の行（詰め物は、まとまりの後ろの境に差し込む）。
    case document
    /// 境 `boundary` に差し込む行（詰め物も同じ境に続ける）。
    case inserted(boundary: Int)
  }

  /// 並列の片側に続けて積む、状態の同じ段。
  struct SideRun {
    /// 先頭の表示行（nil なら詰め物）。
    let line: Int?
    let count: Int
    let style: Int
    /// まとまりの後ろの境。
    let blockEnd: Int
  }
}

extension DiffRows.SideWriter {
  /// 段 `run` を積む。ボタンは先頭の 1 段だけに付ける。
  fileprivate mutating func append(
    _ run: DiffRows.SideRun, as placement: DiffRows.SidePlacement, _ row: DiffRows.StageRow
  ) {
    let boundary: Int
    switch placement {
    case .document:
      if let line = run.line {
        spans.emit(line, style: run.style, override: row.override, gutter: row.gutter)
        return
      }
      boundary = run.blockEnd
    case .inserted(let own): boundary = own
    }
    insertions.appendLines(
      at: boundary,
      (0..<run.count).map { k in
        InsertedLine(
          line: run.line.map { $0 + k }, style: run.style, override: row.override,
          gutterFill: row.gutter.fill, gutterButtons: k == 0 ? row.gutter.buttons : nil,
          numberSelectGroup: row.gutter.selectGroup)
      })
  }
}
