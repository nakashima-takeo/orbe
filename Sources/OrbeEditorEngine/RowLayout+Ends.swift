import Foundation
import OrbeEditorCore

/// 縦の並びの端——最後の項目の上端と、全体の高さ（→ `RowLayout`）。
extension RowLayout {
  /// 最後の項目の上端——縦のスクロールの端。最終行の後に塊が無ければ最終行の最後の段の上端。塊があれば、その下端から 1 行の
  /// 高さ上（差し込んだ行なら最後の行の最後の段の上端。絵の差し込みなら、その下端の 1 行が画面の最上段に来る所で、行より高い絵の
  /// 差し込みの下側まで送れる）。
  func lastTop(lineCount: Int) -> Double {
    guard let index = trailingBlock(lineCount: lineCount) else {
      return y(ofSegment: segments(ofLine: lineCount - 1) - 1, line: lineCount - 1)
    }
    return top(ofBlock: index) + max(0, heights[index] - lineHeight)
  }

  /// 最後の項目の上端（表示の単位。差し込みが無ければ最終行の最後の段）。
  func lastUnit(lineCount: Int) -> Double {
    guard let index = trailingBlock(lineCount: lineCount) else {
      return unit(ofLine: lineCount - 1) + Double(segments(ofLine: lineCount - 1) - 1)
    }
    return unit(ofBlock: index) + max(0, heights[index] - lineHeight) / lineHeight
  }

  /// 最後の項目の上端 + 1（表示の単位。差し込みが無ければ行数）——スクロールバーと印の写像の入力。
  func contentLines(lineCount: Int) -> Double { lastUnit(lineCount: lineCount) + 1 }

  /// 全体の高さ（最後の項目の下端）。
  func totalHeight(lineCount: Int) -> Double {
    Double(segments(before: lineCount)) * lineHeight + prefix[prefix.count - 1]
  }

  /// 最終行の後の最後の塊（無ければ nil）。
  private func trailingBlock(lineCount: Int) -> Int? {
    guard let last = boundaries.last, last >= lineCount else { return nil }
    return boundaries.count - 1
  }
}
