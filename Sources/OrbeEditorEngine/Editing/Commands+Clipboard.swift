import Foundation
import OrbeEditorCore

extension EditCommands {
  static func paste(
    _ string: String, entireLine: Bool, pieces: [String]?, _ state: EditState,
    _ env: EditingEnvironment
  ) -> CommandResult {
    if let parts = ClipboardText.distribution(
      string, pieces: pieces, entireLine: entireLine, cursors: state.cursors.count)
    {
      let order = state.cursors.all.map(\.selection.location).sorted()
      var part: [Int: String] = [:]
      for (location, text) in zip(order, parts) { part[location] = env.lineBreak.normalize(text) }
      return edit(state, env, undo: .other) { cursor in
        part[cursor.selection.location].map { Replacement(cursor.selection, $0) }
      }
    }
    let units = ContiguousArray(env.lineBreak.normalize(string).utf16)
    guard ClipboardText.pastesAboveLine(units, entireLine: entireLine, state.cursors) else {
      return edit(state, env, undo: .other) { Replacement($0.selection, units: units) }
    }
    let starts = Set(
      state.cursors.all.map { env.text.lineStart(env.text.row(containing: $0.position)) })
    let batch = EditBatch(
      starts.map { TextEdit(range: NSRange(location: $0, length: 0), replacement: units) })
    let shift = batch.shiftingPast
    return CommandResult(
      state: EditState(
        cursors: state.cursors.map { Cursor(shift($0.position)) }, mark: state.mark.map(shift)),
      edits: batch, undo: .other)
  }

  static func cut(_ state: EditState, _ env: EditingEnvironment) -> CommandResult {
    delete(state, env) { ClipboardText.cutRange($0, env.text) }
  }

  static func drop(
    _ string: String, at offset: Int, moving: NSRange?, _ state: EditState,
    _ env: EditingEnvironment
  ) -> CommandResult {
    let insert = TextEdit(
      range: NSRange(location: offset, length: 0), replacement: env.lineBreak.normalize(string))
    let batch = EditBatch([insert] + (moving.map { [TextEdit(range: $0, replacement: "")] } ?? []))
    let index = batch.edits.firstIndex(of: insert) ?? 0
    return CommandResult(
      state: EditState(
        cursors: CursorList(.selecting(batch.newRanges[index])), mark: state.mark.map(batch.map)),
      edits: batch, undo: .other)
  }
}
