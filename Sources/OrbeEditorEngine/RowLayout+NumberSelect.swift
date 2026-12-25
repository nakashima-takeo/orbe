import Foundation
import OrbeEditorCore

extension RowLayout {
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

  func reach(from anchor: NumberSelectSpot, towardY y: Double, lineCount: Int) -> LeadingMarkRow {
    reach(
      from: anchor.row, group: anchor.group, kind: .numberSelect, towardY: y, lineCount: lineCount)
  }
}

struct NumberSelectSpot: Equatable, Sendable {
  var row: LeadingMarkRow
  var target: NumberSelectRow
  var group: Int
}
