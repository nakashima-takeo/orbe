import OrbeEditorCore

extension DiffRows.StageGutterBuilder {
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

  private static func nextChange(after k: Int, lines: Int, valid: Int, rows: Int) -> Int {
    k < valid ? valid : k < lines ? lines : rows
  }
}

extension DiffRows {
  enum SidePlacement {
    case document
    case inserted(boundary: Int)
  }

  fileprivate struct SideRun {
    let line: Int?
    let count: Int
    let style: Int
    let blockEnd: Int
  }
}

extension DiffRows.SideWriter {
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
