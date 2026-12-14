import Foundation
import OrbeEditorCore

/// 文書の行の区間の見え方——行の型・もう一方の番号を、行から引く（→ `RowLayout`）。
extension RowLayout {
  /// 文書の行 `line` を含む区間の番号（最初の区間より上なら nil）。
  func span(containing line: Int) -> Int? {
    var low = 0
    var high = spans.count
    while low < high {
      let mid = (low + high) / 2
      if spans[mid].line <= line { low = mid + 1 } else { high = mid }
    }
    return low > 0 ? low - 1 : nil
  }

  /// 文書の行 `line` の行の型の番号。
  func style(ofLine line: Int) -> Int? { span(containing: line).flatMap { spans[$0].style } }

  /// 文書の行 `line` を含む区間（最初の区間より上なら nil）。
  func lineSpan(ofLine line: Int) -> LineSpan? { span(containing: line).map { spans[$0] } }

  /// 文書の行 `line` のもう一方の番号。
  func otherNumber(ofLine line: Int) -> Int? {
    guard let index = span(containing: line), let number = spans[index].otherNumber else {
      return nil
    }
    return number + line - spans[index].line
  }

  /// 最後の区間を除く区間と番号表示ありの差し込んだ行の、左列に描く番号の最大値。
  static func settledNumberMax(contents: [Content], spans: [LineSpan]) -> Int {
    var result = 0
    for content in contents {
      guard case .lines(let lines) = content else { continue }
      for line in lines where line.showsNumber {
        result = max(result, line.line.map { $0 + 1 } ?? 0)
      }
    }
    for (span, next) in zip(spans, spans.dropFirst()) {
      guard let number = span.otherNumber, next.line > span.line else { continue }
      result = max(result, number + next.line - 1 - span.line)
    }
    return result
  }
}
