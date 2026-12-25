import Foundation
import OrbeEditorCore

/// 変更箇所の断片の行を、開いた文書の行へ対応付ける。断片の行番号は断片の中の番号なので、前後の行の並びが最も長く
/// 一致する場所を探す。
enum HarnessDiffLineLocator {
  /// 上下それぞれに照合する行数の上限。
  private static let maxContextRows = 200

  /// 断片 `fragment` の `number` 行目に対応する、`document` の 1 起算の行番号。一致が最も長い場所が 1 つに決まらないか、
  /// 一致が場所の根拠として足りなければ `nil`。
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
    // 末尾の改行の後ろは行ではない。文書の空行と一致する行としては数えない。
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
    // 元の行が消え、`}` や `return nil` のようなありふれた行だけが別の場所に残っていることがある。
    let isWholeFragment = best.matched.count == fragmentRows.count
    let wordRowCount = fragmentRows[best.matched].count { $0.map(wordIDs.contains) ?? false }
    guard isWholeFragment || wordRowCount >= 2 else { return nil }
    return best.row + 1
  }

  /// 起点の隣から `step` の向きへ、続けて一致する行数。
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

  /// 各行の、前後の空白を除いた内容の ID。
  private static func rows(of text: TextRope, id: (String) -> Int?) -> [Int?] {
    (0..<text.lineCount).map { row in
      id(text.substring(text.contentRange(ofRow: row)).trimmingCharacters(in: .whitespaces))
    }
  }
}
