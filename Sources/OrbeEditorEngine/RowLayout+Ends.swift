import Foundation
import OrbeEditorCore

/// 縦の並びの端——最後の項目の上端と、全体の高さ（→ `RowLayout`）。
extension RowLayout {
  /// 最後の項目の上端——縦のスクロールの端。最後の項目が見えている行なら、その行の高さの最後の段の上端。塊か帯なら、その
  /// 下端から 1 行の高さ上（差し込んだ行なら最後の行の最後の段の上端。絵の差し込みと帯なら、その下端の 1 行が画面の
  /// 最上段に来る所で、行より高い絵の差し込みと帯の下側まで送れる）。
  func lastTop(lineCount: Int) -> Double {
    switch lastItem(lineCount: lineCount) {
    case .line(let line, let segment): y(ofSegment: segment, line: line)
    case .block(let index): top(ofBlock: index) + max(0, heights[index] - lineHeight)
    case .band(let index): top(ofBand: index) + max(0, bandHeight - lineHeight)
    }
  }

  /// 最後の項目の上端を、表示の単位で表した値（差し込みが無ければ、最後の見えている行の最後の段）。
  func lastUnit(lineCount: Int) -> Double {
    switch lastItem(lineCount: lineCount) {
    case .line(let line, let segment): unit(ofLine: line) + Double(segment)
    case .block(let index): unit(ofBlock: index) + max(0, heights[index] - lineHeight) / lineHeight
    case .band(let index): unit(ofBand: index) + max(0, bandHeight - lineHeight) / lineHeight
    }
  }

  /// 最後の項目の上端 + 1（表示の単位。差し込みが無ければ行数）——スクロールバーと印の写像の入力。
  func contentLines(lineCount: Int) -> Double { lastUnit(lineCount: lineCount) + 1 }

  /// 全体の高さ（最後の項目の下端）。
  func totalHeight(lineCount: Int) -> Double {
    Double(height(before: lineCount)) * lineHeight + prefix[prefix.count - 1]
      + (bandHeight > 0 ? Double(folds.bandCount) * bandHeight : 0)
  }

  /// 最後の項目——最後の見えている行より後に塊も帯も無ければ、その行の最後の段。あれば、後ろの塊と帯のうち下にある方
  /// （同じ境では、帯が塊の下）。
  private func lastItem(lineCount: Int) -> Item {
    let line = landing(lineCount - 1, toward: -1, lineCount: lineCount)
    let block = boundaries.last.flatMap { $0 > line ? boundaries.count - 1 : nil }
    let band = trailingBand(after: line)
    switch (block, band) {
    case (let block?, let band?):
      return boundaries[block] > folds.starts[band] ? .block(block) : .band(band)
    case (let block?, nil): return .block(block)
    case (nil, let band?): return .band(band)
    case (nil, nil): return .line(line, segment: max(0, height(ofLine: line) - 1))
    }
  }

  /// 最後の見えている行 `line` より後の、帯を持つ最後の畳み（無ければ nil）。
  private func trailingBand(after line: Int) -> Int? {
    guard hasBands else { return nil }
    var index = folds.count - 1
    while index >= 0, folds.starts[index] > line {
      if hasBand(index) { return index }
      index -= 1
    }
    return nil
  }
}
