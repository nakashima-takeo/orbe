import Foundation
import OrbeEditorCore

enum Movement: Equatable, Sendable {
  case left, right, up, down
  case wordLeft, wordRight
  case home
  case end
  case lineStart
  case lineEnd
  case paragraphBackward, paragraphForward
  case documentStart, documentEnd
  case pageUp, pageDown
}

enum CaseChange: Sendable {
  case upper, lower, capitalize
}

enum EditCommand: Equatable, Sendable {
  case move(Movement, extending: Bool)
  case selectAll, selectLine, selectWord
  case insert(String)
  case newline(indents: Bool)
  case tab, backtab, indent
  case literalTab
  case deleteBackward, deleteForward, deleteBackwardDecomposing
  case deleteWordBackward, deleteWordForward
  case deleteSelection
  case deleteToLineStart
  case deleteToLineEnd
  case kill(forward: Bool)
  case yank
  case transpose, transposeWords
  case changeCase(CaseChange)
  case setMark, selectToMark, deleteToMark, swapWithMark
  case centerSelection
  case replace(NSRange, String)
  case paste(String, entireLine: Bool, pieces: [String]? = nil)
  case cut
  case drop(String, at: Int, moving: NSRange?)
  case addNextOccurrence
  case selectAllOccurrences
  case insertCursor(below: Bool)
  case cancel

  var continuesSearch: Bool { self == .addNextOccurrence || self == .selectAllOccurrences }

  var edits: Bool {
    switch self {
    case .move, .selectAll, .selectLine, .selectWord, .setMark, .selectToMark, .swapWithMark,
      .centerSelection, .addNextOccurrence, .selectAllOccurrences, .insertCursor, .cancel:
      false
    case .insert, .newline, .tab, .backtab, .indent, .literalTab, .deleteBackward, .deleteForward,
      .deleteBackwardDecomposing, .deleteWordBackward, .deleteWordForward, .deleteSelection,
      .deleteToLineStart, .deleteToLineEnd, .kill, .yank, .transpose, .transposeWords, .changeCase,
      .deleteToMark, .replace, .paste, .cut, .drop:
      true
    }
  }
}

enum Reveal: Equatable, Sendable {
  case none
  case showing(TextReveal)
  case page(Int)

  static let minimal = Reveal.showing(.minimal)
  static let center = Reveal.showing(.center)
}

struct EditingEnvironment {
  let text: TextRope
  let geometry: any LineGeometry
  let pageLines: Int
  let rows: RowLayout
  let indentation: Indentation
  let lineBreak: LineBreak
  let killBuffer: String
}

struct CommandResult {
  var state: EditState
  var edits = EditBatch.empty
  var undo = UndoKind.other
  var reveal = Reveal.minimal
  var revealing: NSRange?
  var revealingUpstream = false
  var kill: String?
}

enum EditCommands {
  static func run(_ command: EditCommand, _ state: EditState, _ env: EditingEnvironment)
    -> CommandResult
  {
    var result = result(of: command, state, env)
    result.state.lastWasKill = result.kill != nil
    if !command.continuesSearch { result.state.continuation = nil }
    return result
  }

  private static func result(
    of command: EditCommand, _ state: EditState, _ env: EditingEnvironment
  ) -> CommandResult {
    switch command {
    case .move(let movement, let extending):
      return move(movement, extending: extending, state, env)
    case .selectAll:
      let cursor = Cursor.selecting(NSRange(location: 0, length: env.text.length))
      return CommandResult(
        state: EditState(cursors: CursorList(cursor), mark: state.mark), reveal: .none)
    case .selectLine: return select(state, env) { lineSelection($0, env.text) }
    case .selectWord: return select(state, env) { wordSelection(at: $0.position, env.text) }
    case .insert(let string): return type(string, state, env)
    case .newline(let indents): return newline(indents: indents, state, env)
    case .tab: return tab(state, env)
    case .backtab: return shift(outdent: true, state, env)
    case .indent: return shift(outdent: false, state, env)
    case .literalTab: return replaceSelections(with: "\t", undo: .typing(.other), state, env)
    case .deleteBackward: return deleteBackward(state, env)
    case .deleteForward: return deleteForward(state, env)
    case .deleteBackwardDecomposing: return deleteDecomposing(state, env)
    case .deleteWordBackward: return delete(state, env) { deleteWordLeftRange($0, env.text) }
    case .deleteWordForward: return delete(state, env) { deleteWordRightRange($0, env.text) }
    case .deleteSelection: return delete(state, env) { $0.selection }
    case .deleteToLineStart:
      return delete(state, env) { lineStartRange($0, env.text, rows: env.rows) }
    case .deleteToLineEnd:
      return delete(state, env) { lineEndRange($0, env.text, rows: env.rows) }
    case .kill(let forward): return kill(forward: forward, state, env)
    case .yank: return replaceSelections(with: env.killBuffer, undo: .other, state, env)
    case .transpose: return transpose(state, env)
    case .transposeWords: return transposeWords(state, env)
    case .changeCase(let change): return changeCase(change, state, env)
    case .setMark, .selectToMark, .deleteToMark, .swapWithMark:
      return mark(command, state, env)
    case .centerSelection:
      return CommandResult(
        state: EditState(cursors: state.cursors, mark: state.mark), reveal: .center)
    case .replace(let range, let string): return replace(range, with: string, state, env)
    case .paste(let string, let entireLine, let pieces):
      return paste(string, entireLine: entireLine, pieces: pieces, state, env)
    case .cut: return cut(state, env)
    case .drop(let string, let offset, let moving):
      return drop(string, at: offset, moving: moving, state, env)
    case .addNextOccurrence: return addNextOccurrence(state, env)
    case .selectAllOccurrences: return selectAllOccurrences(state, env)
    case .insertCursor(let below): return insertCursor(below: below, state, env)
    case .cancel: return cancel(state)
    }
  }

  static func select(
    _ state: EditState, _ env: EditingEnvironment, _ transform: (Cursor) -> Cursor
  ) -> CommandResult {
    var cursors = state.cursors.map(transform)
    cursors.normalize()
    return CommandResult(state: EditState(cursors: cursors, mark: state.mark))
  }
}
