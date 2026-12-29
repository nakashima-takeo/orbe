import Foundation
import OrbeEditorCore

extension RowLayout {
  struct InsertedRef: Equatable, Sendable {
    var source: Int
    var line: Int
  }

  var insertedSources: [InsertedRef?] {
    var sources: [InsertedRef?] = []
    sources.reserveCapacity(insertedCount)
    for case .lines(let lines) in contents {
      for line in lines {
        sources.append(line.line.map { InsertedRef(source: line.source, line: $0) })
      }
    }
    return sources
  }

  func boundary(ofInserted index: Int) -> Int? {
    guard index >= 0, index < insertedCount else { return nil }
    return boundaries[Self.count(insertedStarts, atOrBelow: index) - 1]
  }

  func insertedHeight(before line: Int, inBlock block: Int) -> Int {
    guard let inserted = wrapping?.inserted else { return line }
    let start = insertedStarts[block]
    return inserted.height(before: start + line) - inserted.height(before: start)
  }

  func height(inBlock block: Int, lines: Int) -> Int {
    insertedHeight(before: lines, inBlock: block)
  }

  func height(ofInserted line: Int, inBlock block: Int) -> Int {
    wrapping?.inserted.height(ofLine: insertedStarts[block] + line) ?? 1
  }

  func wrap(ofInserted line: Int, inBlock block: Int) -> WrappedLine? {
    wrapping?.inserted.wrap(ofLine: insertedStarts[block] + line)
  }

  func segments(ofInserted line: Int, inBlock block: Int) -> Int {
    wrap(ofInserted: line, inBlock: block)?.segments ?? 1
  }

  func inserted(atY y: Double, block: Int, scale: Double = 1) -> (line: Int, segment: Int) {
    guard case .lines(let lines) = contents[block], !lines.isEmpty else { return (0, 0) }
    let total = height(inBlock: block, lines: lines.count)
    let raw = ((y - top(ofBlock: block, scale: scale)) / (lineHeight * scale) + Self.slack)
      .rounded(.down)
    let local = min(max(0, Int(raw)), total - 1)
    return inserted(atHeight: local, block: block)
  }

  func inserted(atHeight unit: Int, block: Int) -> (line: Int, segment: Int) {
    guard let inserted = wrapping?.inserted else { return (unit, 0) }
    let start = insertedStarts[block]
    let found = inserted.line(atHeight: inserted.height(before: start) + unit)
    return (found.line - start, found.offset)
  }
}
