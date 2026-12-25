import CoreGraphics
import Foundation
import OrbeEditorCore

extension EditCommands {
  static func addNextOccurrence(_ state: EditState, _ env: EditingEnvironment) -> CommandResult {
    let text = env.text
    if state.continuation == nil, state.cursors.count > 1,
      SearchQuestion.of(state.cursors.selections, continuing: nil, in: text) == nil
    {
      var cursors = state.cursors.map { cursor in
        guard cursor.selection.length == 0, let word = regularWord(at: cursor.position, text)
        else { return cursor }
        return Cursor.selecting(word)
      }
      cursors.normalize()
      return CommandResult(state: EditState(cursors: cursors, mark: state.mark))
    }
    var next = state
    let match: NSRange
    if let question = state.continuation {
      guard
        let found = TextSearch.firstMatch(
          of: question.needle, in: text, rule: question.rule,
          from: NSMaxRange(state.cursors.last.selection))
      else { return CommandResult(state: state, reveal: .none) }
      match = found
    } else {
      guard let started = startSearch(state, text) else {
        return CommandResult(state: state, reveal: .none)
      }
      next.continuation = started.question
      if let word = started.word {
        match = word
      } else {
        guard
          let found = TextSearch.firstMatch(
            of: started.question.needle, in: text, rule: started.question.rule,
            from: NSMaxRange(state.cursors.last.selection))
        else { return CommandResult(state: next, reveal: .none) }
        match = found
      }
    }
    var cursors = CursorList(
      state.cursors.primary, others: state.cursors.others + [.selecting(match)])
    cursors.normalize()
    next.cursors = cursors
    return CommandResult(state: next, reveal: .showing(.centerIfOutside), revealing: match)
  }

  static func selectAllOccurrences(_ state: EditState, _ env: EditingEnvironment)
    -> CommandResult
  {
    let text = env.text
    guard let question = state.continuation ?? startSearch(state, text)?.question else {
      return CommandResult(state: state, reveal: .none)
    }
    var next = state
    next.continuation = question
    var matches = TextSearch.matches(
      of: question.needle, in: text, rule: question.rule, limit: .max)
    guard !matches.isEmpty else { return CommandResult(state: next, reveal: .none) }
    let primary = state.cursors.primary.selection
    if let index = matches.firstIndex(where: {
      max($0.location, primary.location) <= min(NSMaxRange($0), NSMaxRange(primary))
    }) {
      matches.swapAt(0, index)
    }
    var cursors = CursorList(
      .selecting(matches[0]), others: matches.dropFirst().map { .selecting($0) })
    cursors.normalize()
    next.cursors = cursors
    return CommandResult(state: next, reveal: .none)
  }

  private static func startSearch(_ state: EditState, _ text: TextRope) -> (
    question: SearchQuestion, word: NSRange?
  )? {
    let selection = state.cursors.primary.selection
    guard selection.length == 0 else {
      return (SearchQuestion(needle: text.substring(selection), rule: .find), nil)
    }
    guard let word = regularWord(at: selection.location, text) else { return nil }
    let rule: MatchRule = state.cursors.count == 1 ? .word : .find
    return (SearchQuestion(needle: text.substring(word), rule: rule), word)
  }

  static func insertCursor(below: Bool, _ state: EditState, _ env: EditingEnvironment)
    -> CommandResult
  {
    var added: [Cursor] = []
    added.reserveCapacity(state.cursors.count * 2)
    for cursor in state.cursors.all {
      added.append(cursor)
      added.append(translated(cursor, by: below ? 1 : -1, env))
    }
    guard var cursors = CursorList(added) else { return CommandResult(state: state) }
    cursors.normalize()
    let all = cursors.all
    let edge =
      (below
        ? all.max { $0.position < $1.position } : all.min { $0.position < $1.position })
      ?? cursors.primary
    return CommandResult(
      state: EditState(cursors: cursors, mark: state.mark),
      revealing: NSRange(location: edge.position, length: 0), revealingUpstream: edge.upstream)
  }

  private static func translated(_ cursor: Cursor, by lines: Int, _ env: EditingEnvironment)
    -> Cursor
  {
    let text = env.text
    func moved(_ end: Cursor) -> Cursor {
      let row = text.row(containing: end.position)
      let place = env.geometry.place(
        ofColumn: end.position - text.lineStart(row), row: row, upstream: end.upstream)
      let x = end.desiredX ?? place.x
      var target = (row: row, segment: place.segment)
      while true {
        target = stepped(from: target, by: lines, skipsFolds: false, env.rows, text)
        guard target.row >= 0, target.row < text.lineCount else { return end }
        let found = env.geometry.column(atX: x, row: target.row, segment: target.segment)
        let position = text.lineStart(target.row) + found.column
        guard position == end.position else {
          return Cursor(position, desiredX: x, upstream: found.upstream)
        }
      }
    }
    let anchor = moved(
      Cursor(
        cursor.anchor, desiredX: cursor.anchorDesiredX,
        upstream: cursor.upstream(at: cursor.anchor)))
    let position = moved(
      Cursor(cursor.position, desiredX: cursor.desiredX, upstream: cursor.upstream))
    return Cursor(
      selectionStart: NSRange(location: anchor.position, length: 0), unit: .character,
      position: position.position, desiredX: position.desiredX, anchorDesiredX: anchor.desiredX,
      upstream: position.upstream)
  }

  static func cancel(_ state: EditState) -> CommandResult {
    let primary = state.cursors.primary
    if state.cursors.count > 1 {
      return CommandResult(state: EditState(cursors: CursorList(primary), mark: state.mark))
    }
    guard primary.hasSelection else { return CommandResult(state: state, reveal: .none) }
    return CommandResult(
      state: EditState(
        cursors: CursorList(Cursor(primary.position, upstream: primary.upstream)), mark: state.mark)
    )
  }
}
