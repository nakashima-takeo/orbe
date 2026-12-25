import Foundation
import OrbeEditorCore

struct MarkedClause: Equatable, Sendable {
  var range: NSRange
  var active: Bool
  var underline: UInt32?
  var background: UInt32?
}

struct MarkedAppearance: Equatable, Sendable {
  var clauses: [MarkedClause] = []
  var filled = false
}

enum CompositionEnd {
  case commit, cancel
}

struct Composition {
  var marked: [NSRange?]
  var selection: NSRange
  var appearance: MarkedAppearance
  let cursorsBefore: CursorList
  let textBefore: TextRope
  var changes: EditBatch
  var replacesCommitted: Bool

  var range: NSRange { marked.first.flatMap { $0 } ?? NSRange(location: 0, length: 0) }
}

enum CompositionRules {
  static func target(
    _ replacement: NSRange, marked: NSRange?, selection: NSRange, length: Int
  ) -> NSRange {
    self.replacement(replacement, length: length) ?? marked ?? selection
  }

  static func replacement(_ range: NSRange, length: Int) -> NSRange? {
    guard range.location != NSNotFound, range.location >= 0, range.length >= 0,
      range.length <= length - range.location
    else { return nil }
    return range
  }

  static func targets(_ target: NSRange, bases: [NSRange], in text: TextRope) -> [NSRange] {
    guard let primary = bases.first else { return [] }
    let before = target.location - primary.location
    let after = NSMaxRange(target) - NSMaxRange(primary)
    return bases.indices.map { index in
      guard index > 0 else { return target }
      let base = bases[index]
      let lower = text.lineStart(text.row(containing: base.location))
      let upper = max(
        NSMaxRange(base),
        NSMaxRange(text.contentRange(ofRow: text.row(containing: NSMaxRange(base))))
      )
      var start = min(max(base.location + before, lower), upper)
      if start < upper { start = max(lower, text.grapheme(containing: start).location) }
      var end = min(max(NSMaxRange(base) + after, start), upper)
      if end > start { end = min(upper, NSMaxRange(text.grapheme(containing: end - 1))) }
      return NSRange(location: start, length: end - start)
    }
  }

  static func accepted(_ targets: [NSRange], candidates: [Bool]? = nil) -> [Bool] {
    guard let primary = targets.first else { return [] }
    func conflicts(_ a: NSRange, _ b: NSRange) -> Bool {
      a.location == b.location || (a.location < NSMaxRange(b) && b.location < NSMaxRange(a))
    }
    var accepted = [Bool](repeating: false, count: targets.count)
    accepted[0] = true
    var last: NSRange?
    for index in targets.indices.sorted(by: { targets[$0].location < targets[$1].location }) {
      let range = targets[index]
      if index > 0 {
        guard candidates?[index] ?? true, !conflicts(range, primary),
          last.map({ !conflicts($0, range) }) ?? true
        else {
          continue
        }
        accepted[index] = true
      }
      last = range
    }
    return accepted
  }

  static func innerSelection(_ selected: NSRange, at location: Int, length: Int) -> NSRange {
    let start = min(max(0, selected.location == NSNotFound ? length : selected.location), length)
    let end = min(start + max(0, selected.length), length)
    return NSRange(location: location + start, length: end - start)
  }

  static func selection(_ selection: NSRange, after edit: TextEdit) -> NSRange {
    self.selection(
      selection, after: edit, inserted: edit.newRange,
      shift: { $0 + (NSMaxRange(edit.range) <= $0 ? edit.change : 0) })
  }

  static func selection(
    _ selection: NSRange, after edit: TextEdit, inserted: NSRange, shift: (Int) -> Int
  ) -> NSRange {
    let range = edit.range
    let end = NSMaxRange(selection)
    if selection.location >= NSMaxRange(range) {
      let start = shift(selection.location)
      return NSRange(location: start, length: shift(end) - start)
    }
    if end < range.location || (selection.length > 0 && end == range.location) {
      let start = shift(selection.location)
      let own = NSMaxRange(range) <= end ? edit.change : 0
      return NSRange(location: start, length: shift(end) - own - start)
    }
    return NSRange(location: NSMaxRange(inserted), length: 0)
  }

  static func replacesCommitted(_ target: NSRange, marked: NSRange?, selection: NSRange) -> Bool {
    if let marked { return target != marked }
    return target != selection
  }

  static func net(_ changes: EditBatch, before: TextRope) -> EditBatch {
    EditBatch(
      changes.edits.compactMap { whole in
        let old = before.units(in: whole.range)
        guard old != whole.replacement else { return nil }
        return whole.narrowed(replacing: old)
      })
  }

  static func undoKind(_ net: EditBatch, replacesCommitted: Bool) -> UndoKind {
    guard !replacesCommitted, let first = net.edits.first,
      net.edits.allSatisfy({ $0.replacement == first.replacement })
    else { return .other }
    return first.replacement == ContiguousArray(" ".utf16) ? .typing(.firstSpace) : .typing(.other)
  }
}
