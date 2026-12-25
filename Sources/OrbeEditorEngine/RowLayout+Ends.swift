import Foundation
import OrbeEditorCore

extension RowLayout {
  func lastTop(lineCount: Int) -> Double {
    switch lastItem(lineCount: lineCount) {
    case .line(let line, let segment): y(ofSegment: segment, line: line)
    case .block(let index): top(ofBlock: index) + max(0, heights[index] - lineHeight)
    case .band(let index): top(ofBand: index) + max(0, bandHeight - lineHeight)
    }
  }

  func lastUnit(lineCount: Int) -> Double {
    switch lastItem(lineCount: lineCount) {
    case .line(let line, let segment): unit(ofLine: line) + Double(segment)
    case .block(let index): unit(ofBlock: index) + max(0, heights[index] - lineHeight) / lineHeight
    case .band(let index): unit(ofBand: index) + max(0, bandHeight - lineHeight) / lineHeight
    }
  }

  func contentLines(lineCount: Int) -> Double { lastUnit(lineCount: lineCount) + 1 }

  func totalHeight(lineCount: Int) -> Double {
    Double(height(before: lineCount)) * lineHeight + prefix[prefix.count - 1]
      + (bandHeight > 0 ? Double(folds.bandCount) * bandHeight : 0)
  }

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
