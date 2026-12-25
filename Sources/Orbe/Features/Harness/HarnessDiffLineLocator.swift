import Foundation
import OrbeEditorCore

enum HarnessDiffLineLocator {
  private static let maxContextRows = 200

  static func line(for number: Int, in fragment: String, document: TextRope) -> Int? {
    var ids: [String: Int] = [:]
    var wordIDs: Set<Int> = []
    var fragmentRows = rows(of: TextRope(fragment)) { content in
      if let id = ids[content] { return id }
      let id = ids.count
      ids[content] = id
      if content.contains(where: { $0.isLetter || $0.isNumber }) { wordIDs.insert(id) }
      return id
    }
    if fragment.utf8.last == 0x0A { fragmentRows.removeLast() }
    let origin = number - 1
    guard fragmentRows.indices.contains(origin) else { return nil }
    let documentRows = rows(of: document) { ids[$0] }

    var best: (row: Int, matched: ClosedRange<Int>)?
    var isUnique = false
    for row in documentRows.indices where documentRows[row] == fragmentRows[origin] {
      let above = matchLength(fragmentRows, documentRows, from: (origin, row), step: -1)
      let below = matchLength(fragmentRows, documentRows, from: (origin, row), step: 1)
      let matched = (origin - above)...(origin + below)
      if let current = best, matched.count <= current.matched.count {
        if matched.count == current.matched.count { isUnique = false }
      } else {
        best = (row, matched)
        isUnique = true
      }
    }
    guard let best, isUnique else { return nil }
    let isWholeFragment = best.matched.count == fragmentRows.count
    let wordRowCount = fragmentRows[best.matched].count { $0.map(wordIDs.contains) ?? false }
    guard isWholeFragment || wordRowCount >= 2 else { return nil }
    return best.row + 1
  }

  private static func matchLength(
    _ fragment: [Int?], _ document: [Int?], from origin: (fragment: Int, document: Int), step: Int
  ) -> Int {
    var length = 0
    while length < maxContextRows {
      let offset = (length + 1) * step
      let (left, right) = (origin.fragment + offset, origin.document + offset)
      guard fragment.indices.contains(left), document.indices.contains(right),
        fragment[left] == document[right]
      else { break }
      length += 1
    }
    return length
  }

  private static func rows(of text: TextRope, id: (String) -> Int?) -> [Int?] {
    (0..<text.lineCount).map { row in
      id(text.substring(text.contentRange(ofRow: row)).trimmingCharacters(in: .whitespaces))
    }
  }
}
