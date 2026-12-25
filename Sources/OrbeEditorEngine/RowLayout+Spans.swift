import Foundation
import OrbeEditorCore

extension RowLayout {
  func span(containing line: Int) -> Int? {
    var low = 0
    var high = spans.count
    while low < high {
      let mid = (low + high) / 2
      if spans[mid].line <= line { low = mid + 1 } else { high = mid }
    }
    return low > 0 ? low - 1 : nil
  }

  func style(ofLine line: Int) -> Int? { span(containing: line).flatMap { spans[$0].style } }

  func lineSpan(ofLine line: Int) -> LineSpan? { span(containing: line).map { spans[$0] } }

  func otherNumber(ofLine line: Int) -> Int? {
    guard let index = span(containing: line), let number = spans[index].otherNumber else {
      return nil
    }
    return number + line - spans[index].line
  }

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
