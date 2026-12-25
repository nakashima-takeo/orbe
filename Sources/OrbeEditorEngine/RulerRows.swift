import Foundation
import OrbeEditorCore

final class RulerRows {
  struct Mapped {
    var ranges: [NSRange] = []
    var rows: [ClosedRange<Int>] = []
    var revision = -1
    var generation = 0
  }

  private var find = Mapped()
  private var word = Mapped()
  private(set) var remappedInFrame = 0

  func receive(_ edits: [RowEdit]) {
    for edit in edits where !edit.rolesOnly {
      Self.shift(&find, by: edit)
      Self.shift(&word, by: edit)
    }
  }

  func find(_ highlights: Highlights, text: TextRope) -> Mapped {
    remappedInFrame = 0
    update(&find, highlights.find, revision: highlights.findRevision, text: text)
    return find
  }

  func word(_ highlights: Highlights, text: TextRope) -> Mapped {
    update(&word, highlights.word, revision: highlights.wordRevision, text: text)
    return word
  }

  private func update(_ mapped: inout Mapped, _ ranges: [NSRange], revision: Int, text: TextRope) {
    guard revision != mapped.revision else { return }
    mapped.revision = revision
    guard ranges != mapped.ranges else { return }
    mapped.ranges = ranges
    mapped.rows = text.rows(ofAscending: ranges)
    mapped.generation += 1
    remappedInFrame += ranges.count
  }

  private static func shift(_ mapped: inout Mapped, by edit: RowEdit) {
    guard !mapped.ranges.isEmpty else { return }
    guard let change = edit.text else {
      mapped = Mapped(revision: -1, generation: mapped.generation + 1)
      return
    }
    let range = change.range
    let delta = change.replacementLength - range.length
    let rowDelta = edit.inserted - edit.rows.count
    var ranges: [NSRange] = []
    var rows: [ClosedRange<Int>] = []
    ranges.reserveCapacity(mapped.ranges.count)
    rows.reserveCapacity(mapped.rows.count)
    for (item, row) in zip(mapped.ranges, mapped.rows) {
      if NSMaxRange(item) <= range.location {
        ranges.append(item)
        rows.append(row)
      } else if item.location >= NSMaxRange(range) {
        ranges.append(NSRange(location: item.location + delta, length: item.length))
        rows.append((row.lowerBound + rowDelta)...(row.upperBound + rowDelta))
      }
    }
    mapped.ranges = ranges
    mapped.rows = rows
    mapped.generation += 1
  }
}

struct RulerSpans {
  struct Key: Equatable {
    var find: Int
    var word: Int
    var marks: LineMarks
    var lineCount: Int
    var rows: Int
    var scrollLines: CGFloat
    var visibleLines: CGFloat
    var height: CGFloat
    var scale: CGFloat
    var current: NSRange?
  }

  var key: Key?
  var groups: [(kind: Kind, spans: [OverviewRuler.Span])] = []

  struct CaretKey: Equatable {
    var carets: [Int]
    var upstream: [Int]
    var version: Int
    var rows: Int
    var scrollLines: CGFloat
    var visibleLines: CGFloat
    var height: CGFloat
    var scale: CGFloat
  }

  var caretKey: CaretKey?
  var caretSpans: [OverviewRuler.Span] = []

  enum Kind {
    case added, modified, removed, word, find

    var lane: OverviewRuler.Lane {
      switch self {
      case .added, .modified, .removed: .left
      case .word, .find: .center
      }
    }
  }
}
