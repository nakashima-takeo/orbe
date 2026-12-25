import CoreGraphics
import Foundation
import OrbeEditorCore

extension EditCommands {
  static func move(
    _ movement: Movement, extending: Bool, _ state: EditState, _ env: EditingEnvironment
  ) -> CommandResult {
    let alone = state.cursors.count == 1
    var cursors = state.cursors.map {
      landed(
        move($0, movement, extending: extending, alone: alone, env), from: $0.position,
        extending: extending, env)
    }
    cursors.normalize()
    let reveal: Reveal
    switch movement {
    case .pageUp: reveal = .page(-env.pageLines)
    case .pageDown: reveal = .page(env.pageLines)
    default: reveal = .minimal
    }
    return CommandResult(state: EditState(cursors: cursors, mark: state.mark), reveal: reveal)
  }

  static func move(
    _ cursor: Cursor, _ movement: Movement, extending: Bool, alone: Bool,
    _ env: EditingEnvironment
  ) -> Cursor {
    let text = env.text
    let collapses = cursor.hasSelection && !extending
    switch movement {
    case .left:
      if collapses {
        let start = cursor.selection.location
        return Cursor(start, upstream: cursor.upstream(at: start))
      }
      return cursor.moved(to: text.previousBoundary(before: cursor.position), extending: extending)
    case .right:
      if collapses {
        let end = NSMaxRange(cursor.selection)
        return Cursor(end, upstream: cursor.upstream(at: end))
      }
      return cursor.moved(to: text.nextBoundary(after: cursor.position), extending: extending)
    case .up, .pageUp:
      return vertical(cursor, by: movement == .up ? -1 : -env.pageLines, extending: extending, env)
    case .down, .pageDown:
      return vertical(cursor, by: movement == .down ? 1 : env.pageLines, extending: extending, env)
    case .wordLeft:
      return cursor.moved(
        to: wordLeft(from: cursor.position, text, alone: alone), extending: extending)
    case .wordRight:
      return cursor.moved(to: wordRight(from: cursor.position, text), extending: extending)
    case .home:
      return home(cursor, extending: extending, env)
    case .end:
      return end(cursor, extending: extending, env)
    case .lineEnd:
      let row = text.row(containing: cursor.position)
      return cursor.moved(to: NSMaxRange(text.contentRange(ofRow: row)), extending: extending)
    case .lineStart:
      return cursor.moved(
        to: text.lineStart(text.row(containing: cursor.position)), extending: extending)
    case .paragraphBackward:
      return cursor.moved(to: paragraphBackward(from: cursor.position, text), extending: extending)
    case .paragraphForward:
      return cursor.moved(to: paragraphForward(from: cursor.position, text), extending: extending)
    case .documentStart:
      return cursor.moved(to: 0, extending: extending)
    case .documentEnd:
      return cursor.moved(to: text.length, extending: extending)
    }
  }

  static func landed(
    _ cursor: Cursor, from origin: Int, extending: Bool, _ env: EditingEnvironment
  ) -> Cursor {
    guard env.rows.hasFolds else { return cursor }
    let text = env.text
    let row = text.row(containing: cursor.position)
    let line = env.rows.landing(
      row, toward: cursor.position >= origin ? 1 : -1, lineCount: text.lineCount)
    guard line != row else { return cursor }
    let offset = line > row ? text.lineStart(line) : NSMaxRange(text.contentRange(ofRow: line))
    return cursor.moved(to: offset, extending: extending, desiredX: cursor.desiredX)
  }

  private static func home(_ cursor: Cursor, extending: Bool, _ env: EditingEnvironment) -> Cursor {
    let text = env.text
    let row = text.row(containing: cursor.position)
    let start = text.lineStart(row)
    let segment = env.rows.segment(
      ofColumn: cursor.position - start, line: row, upstream: cursor.upstream)
    let head = start + env.rows.columns(ofSegment: segment, line: row).head
    if segment > 0, cursor.position != head {
      return cursor.moved(to: head, extending: extending)
    }
    let first = firstNonWhitespace(ofRow: row, text) ?? start
    let target = cursor.position == first ? start : first
    return cursor.moved(to: target, extending: extending)
  }

  private static func end(_ cursor: Cursor, extending: Bool, _ env: EditingEnvironment) -> Cursor {
    let text = env.text
    let row = text.row(containing: cursor.position)
    let content = text.contentRange(ofRow: row)
    let start = content.location
    let segment = env.rows.segment(
      ofColumn: cursor.position - start, line: row, upstream: cursor.upstream)
    if let tail = env.rows.columns(ofSegment: segment, line: row).tail, tail < content.length,
      cursor.position != start + tail
    {
      return cursor.moved(to: start + tail, extending: extending, upstream: true)
    }
    return cursor.moved(to: NSMaxRange(content), extending: extending)
  }

  private static func vertical(
    _ cursor: Cursor, by lines: Int, extending: Bool, _ env: EditingEnvironment
  ) -> Cursor {
    let text = env.text
    let collapses = cursor.hasSelection && !extending
    let from =
      collapses
      ? (lines < 0 ? cursor.selection.location : NSMaxRange(cursor.selection)) : cursor.position
    let row = text.row(containing: from)
    let place = env.geometry.place(
      ofColumn: from - text.lineStart(row), row: row, upstream: cursor.upstream(at: from))
    let x = cursor.desiredX ?? place.x
    let origin = (row: row, segment: place.segment)
    let target =
      abs(lines) > 1
      ? env.rows.stop(
        from: paged(from: origin, by: lines, env.rows), toward: lines, skipsFolds: true, in: text)
      : stepped(from: origin, by: lines, skipsFolds: true, env.rows, text)
    if target.row < 0 {
      return cursor.moved(to: 0, extending: extending, desiredX: from == 0 ? nil : x)
    }
    if target.row >= text.lineCount {
      let atEnd = from == text.length
      return cursor.moved(to: text.length, extending: extending, desiredX: atEnd ? nil : x)
    }
    let found = env.geometry.column(atX: x, row: target.row, segment: target.segment)
    return cursor.moved(
      to: text.lineStart(target.row) + found.column, extending: extending, desiredX: x,
      upstream: found.upstream)
  }

  static func stepped(
    from: (row: Int, segment: Int), by lines: Int, skipsFolds: Bool, _ rows: RowLayout,
    _ text: TextRope
  ) -> (row: Int, segment: Int) {
    var next = (row: from.row, segment: from.segment + lines)
    if next.segment < 0 {
      next.row -= 1
      next.segment = next.row >= 0 ? rows.segments(ofLine: next.row) - 1 : 0
    } else if next.segment >= rows.segments(ofLine: from.row) {
      next = (from.row + 1, 0)
    }
    return rows.stop(from: next, toward: lines, skipsFolds: skipsFolds, in: text)
  }

  private static func paged(
    from: (row: Int, segment: Int), by lines: Int, _ rows: RowLayout
  ) -> (row: Int, segment: Int) {
    let y = rows.y(ofSegment: from.segment, line: from.row) + Double(lines) * rows.lineHeight
    switch rows.item(atY: y) {
    case .line(let line, let segment):
      if lines > 0, RowLayout.textSegment(segment, in: rows.wrap(ofLine: line)) == nil {
        return (line + 1, 0)
      }
      return (line, rows.clampedTextSegment(segment, line: line))
    case .block(let index):
      return beyond(boundary: rows.boundaries[index], down: lines > 0, rows)
    case .band(let index):
      return beyond(boundary: rows.fold(index).lowerBound, down: lines > 0, rows)
    }
  }

  private static func beyond(boundary: Int, down: Bool, _ rows: RowLayout) -> (
    row: Int, segment: Int
  ) {
    guard !down else { return (boundary, 0) }
    let line = boundary - 1
    return (line, line >= 0 ? rows.segments(ofLine: line) - 1 : 0)
  }

  static func wordLeft(from offset: Int, _ text: TextRope, alone: Bool) -> Int {
    var row = text.row(containing: offset)
    var column = offset - text.lineStart(row)
    if column == 0, row > 0 {
      row -= 1
      column = text.contentRange(ofRow: row).length
    }
    let line = LineWindow(row: row, around: column, text)
    var word = line.words.previousWord(before: line.local(column))
    if alone, let found = word, found.kind == .separator, found.end - found.start == 1,
      found.nextClass == .regular
    {
      word = line.words.previousWord(before: found.start)
    }
    return line.start + (word?.start ?? line.local(0))
  }

  static func wordRight(from offset: Int, _ text: TextRope) -> Int {
    var row = text.row(containing: offset)
    var column = offset - text.lineStart(row)
    if column == text.contentRange(ofRow: row).length, row + 1 < text.lineCount {
      row += 1
      column = 0
    }
    let line = LineWindow(row: row, around: column, text)
    var word = line.words.nextWord(from: line.local(column))
    if let found = word, found.kind == .separator, found.end - found.start == 1,
      found.nextClass == .regular
    {
      word = line.words.nextWord(from: found.end)
    }
    return line.start + (word?.end ?? line.words.units.count)
  }

  static func firstNonWhitespace(ofRow row: Int, _ text: TextRope) -> Int? {
    let content = text.contentRange(ofRow: row)
    let units = text.units(in: content)
    return units.firstIndex { $0 != 0x20 && $0 != 0x09 }.map { content.location + $0 }
  }

  private static func paragraphBackward(from offset: Int, _ text: TextRope) -> Int {
    let row = text.row(containing: offset)
    let start = text.lineStart(row)
    return offset == start && row > 0 ? text.lineStart(row - 1) : start
  }

  private static func paragraphForward(from offset: Int, _ text: TextRope) -> Int {
    let row = text.row(containing: offset)
    let end = NSMaxRange(text.contentRange(ofRow: row))
    return offset == end && row + 1 < text.lineCount
      ? NSMaxRange(text.contentRange(ofRow: row + 1)) : end
  }

  static func lineSelection(_ cursor: Cursor, _ text: TextRope) -> Cursor {
    let rows = text.rows(of: cursor.selection)
    let range = NSRange(
      location: text.lineStart(rows.lowerBound),
      length: text.lineEnd(rows.upperBound) - text.lineStart(rows.lowerBound))
    return Cursor(selectionStart: range, unit: .line, position: NSMaxRange(range))
  }

  static func wordSelection(at offset: Int, _ text: TextRope) -> Cursor {
    let range = wordRange(at: offset, text)
    return Cursor(selectionStart: range, unit: .word, position: NSMaxRange(range))
  }

  static func wordRange(at offset: Int, _ text: TextRope) -> NSRange {
    let row = text.row(containing: offset)
    let line = LineWindow(row: row, around: offset - text.lineStart(row), text)
    let column = line.local(offset - text.lineStart(row))
    let previous = line.words.previousWord(before: column)
    let next = line.words.nextWord(from: column)
    func touches(_ word: Word?, _ kind: WordKind) -> Word? {
      guard let word, word.kind == kind, word.start <= column else { return nil }
      return kind == .regular ? (column <= word.end ? word : nil) : (column < word.end ? word : nil)
    }
    if let word = touches(previous, .regular) ?? touches(previous, .separator)
      ?? touches(next, .regular) ?? touches(next, .separator)
    {
      return NSRange(location: line.start + word.start, length: word.end - word.start)
    }
    let start = previous?.end ?? 0
    let end = next?.start ?? line.words.units.count
    return NSRange(location: line.start + start, length: end - start)
  }

  static func regularWord(at offset: Int, _ text: TextRope) -> NSRange? {
    let row = text.row(containing: offset)
    let line = LineWindow(row: row, around: offset - text.lineStart(row), text)
    let column = line.local(offset - text.lineStart(row))
    for word in [line.words.previousWord(before: column), line.words.nextWord(from: column)] {
      guard let word, word.kind == .regular, word.start <= column, column <= word.end else {
        continue
      }
      return NSRange(location: line.start + word.start, length: word.end - word.start)
    }
    return nil
  }

  static func extendByWord(
    _ cursor: Cursor, to offset: Int, upstream: Bool = false, _ text: TextRope
  ) -> Cursor {
    let row = text.row(containing: offset)
    let line = LineWindow(row: row, around: offset - text.lineStart(row), text)
    let column = line.local(offset - text.lineStart(row))
    var bounds = NSRange(location: offset, length: 0)
    for word in [line.words.previousWord(before: column), line.words.nextWord(from: column)] {
      guard let word, word.kind == .regular, word.start < column, column < word.end else {
        continue
      }
      bounds = NSRange(location: line.start + word.start, length: word.end - word.start)
      break
    }
    let start = cursor.selectionStart
    func contains(_ x: Int) -> Bool { start.location <= x && x <= NSMaxRange(start) }
    var target: Int
    if contains(offset) {
      target = NSMaxRange(start)
    } else if offset <= start.location {
      target = bounds.location
      if contains(target) { target = NSMaxRange(start) }
    } else {
      target = NSMaxRange(bounds)
      if contains(target) { target = start.location }
    }
    return cursor.moved(to: target, extending: true, upstream: upstream && target == offset)
  }

  static func extendByLine(_ cursor: Cursor, toRow row: Int, _ text: TextRope) -> Cursor {
    let entering = text.row(containing: cursor.selectionStart.location)
    let target =
      row < entering
      ? text.lineStart(row) : row > entering ? text.lineEnd(row) : NSMaxRange(cursor.selectionStart)
    return cursor.moved(to: target, extending: true)
  }
}

struct LineWindow {
  static let maxLength = 2048
  let start: Int
  let skipped: Int
  let words: LineWords

  init(row: Int, around column: Int, _ text: TextRope) {
    let content = text.contentRange(ofRow: row)
    var range = content
    if content.length > Self.maxLength {
      let from = min(max(0, column - Self.maxLength / 2), content.length - Self.maxLength)
      let lower = text.grapheme(containing: content.location + from).location
      let end = content.location + from + Self.maxLength
      let upper =
        end < NSMaxRange(content)
        ? min(NSMaxRange(text.grapheme(containing: end - 1)), NSMaxRange(content)) : end
      range = NSRange(location: lower, length: upper - lower)
    }
    start = range.location
    skipped = range.location - content.location
    words = LineWords(text.units(in: range))
  }

  func local(_ column: Int) -> Int {
    min(max(0, column - skipped), words.units.count)
  }
}
