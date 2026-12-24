import Foundation
import OrbeEditorCore

/// 変更行の行番号選択（→ `SurfaceRows.numberSelectTarget`）。
extension RowLayout {
  /// y にある、行番号選択できる行（`lineCount` 行の文書。選択不可の行・詰め物・帯・絵の上なら nil）。
  func numberSelectSpot(atY y: Double, lineCount: Int) -> NumberSelectSpot? {
    guard hasNumberSelect else { return nil }
    switch item(atY: y) {
    case .line(let line, _):
      guard (0..<lineCount).contains(line) else { return nil }
      return numberSelectSpot(of: .document(line), lineCount: lineCount)
    case .block(let index):
      guard case .lines(let lines) = contents[index], !lines.isEmpty else { return nil }
      return numberSelectSpot(
        of: .inserted(block: index, line: inserted(atY: y, block: index).line),
        lineCount: lineCount)
    case .band:
      return nil
    }
  }

  /// y にある行（`lineCount` 行の文書）と、その行番号選択の組。詰め物・帯・絵の上と、最終行より下なら nil。
  func pressedRow(atY y: Double, lineCount: Int) -> (row: NumberSelectRow, group: Int?)? {
    switch item(atY: y) {
    case .line(let line, _):
      guard (0..<lineCount).contains(line) else { return nil }
      return (.document(line), lineSpan(ofLine: line)?.numberSelectGroup)
    case .block(let index):
      guard case .lines(let lines) = contents[index], !lines.isEmpty else { return nil }
      let pressed = lines[inserted(atY: y, block: index).line]
      guard let line = pressed.line else { return nil }
      return (.inserted(source: pressed.source, line: line), pressed.numberSelectGroup)
    case .band:
      return nil
    }
  }

  /// 行 `row` の、行番号選択できる行としての値（選択の組が無ければ nil）。
  func numberSelectSpot(of row: LeadingMarkRow, lineCount: Int) -> NumberSelectSpot? {
    switch row {
    case .document(let line):
      guard (0..<lineCount).contains(line),
        let group = lineSpan(ofLine: line)?.numberSelectGroup
      else { return nil }
      return NumberSelectSpot(row: row, target: .document(line), group: group)
    case .inserted(let block, let offset):
      guard block < contents.count, case .lines(let lines) = contents[block],
        lines.indices.contains(offset), let group = lines[offset].numberSelectGroup,
        let sourceLine = lines[offset].line
      else { return nil }
      return NumberSelectSpot(
        row: row, target: .inserted(source: lines[offset].source, line: sourceLine), group: group)
    }
  }

  /// 行番号選択できる行 `anchor` から、y にある所へ向けて同一組の行を並びの順に辿った到達行。
  func reach(from anchor: NumberSelectSpot, towardY y: Double, lineCount: Int) -> LeadingMarkRow {
    reach(
      from: anchor.row, group: anchor.group, kind: .numberSelect, towardY: y, lineCount: lineCount)
  }
}

/// 行番号選択できる行 1 つ——描く行・知らせる行・選択の組。
struct NumberSelectSpot: Equatable, Sendable {
  var row: LeadingMarkRow
  var target: NumberSelectRow
  var group: Int
}
