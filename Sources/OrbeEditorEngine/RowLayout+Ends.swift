import Foundation
import OrbeEditorCore

/// 縦の並びの端——最後の項目の上端と、全体の高さ（→ `RowLayout`）。
extension RowLayout {
  /// 最後の項目の上端——縦のスクロールの端。最後の見えている行の後に塊が無ければ、その行の高さの最後の段の上端。塊があれば、
  /// その下端から 1 行の高さ上（差し込んだ行なら最後の行の最後の段の上端。絵の差し込みなら、その下端の 1 行が画面の最上段に
  /// 来る所で、行より高い絵の差し込みの下側まで送れる）。
  func lastTop(lineCount: Int) -> Double {
    let line = landing(lineCount - 1, toward: -1, lineCount: lineCount)
    guard let index = trailingBlock(after: line) else {
      return y(ofSegment: max(0, height(ofLine: line) - 1), line: line)
    }
    return top(ofBlock: index) + max(0, heights[index] - lineHeight)
  }

  /// 最後の項目の上端（表示の単位。差し込みが無ければ最後の見えている行の最後の段）。
  func lastUnit(lineCount: Int) -> Double {
    let line = landing(lineCount - 1, toward: -1, lineCount: lineCount)
    guard let index = trailingBlock(after: line) else {
      return unit(ofLine: line) + Double(max(0, height(ofLine: line) - 1))
    }
    return unit(ofBlock: index) + max(0, heights[index] - lineHeight) / lineHeight
  }

  /// 最後の項目の上端 + 1（表示の単位。差し込みが無ければ行数）——スクロールバーと印の写像の入力。
  func contentLines(lineCount: Int) -> Double { lastUnit(lineCount: lineCount) + 1 }

  /// 全体の高さ（最後の項目の下端）。
  func totalHeight(lineCount: Int) -> Double {
    Double(height(before: lineCount)) * lineHeight + prefix[prefix.count - 1]
  }

  /// 最後の見えている行 `line` より後の最後の塊（無ければ nil。その行より後の行は、どれも畳まれている）。
  private func trailingBlock(after line: Int) -> Int? {
    guard let last = boundaries.last, last > line else { return nil }
    return boundaries.count - 1
  }
}
