import Foundation
import OrbeEditorCore

extension RowLayout {
  struct Block {
    var line: Int
    var content: Content
    var height: Double = 0
  }

  struct Wrapping: Sendable {
    let width: Double
    let tabWidth: Double
    var version: Int
    var lines: LineWraps
    var inserted: LineWraps
  }
}

extension RowLayout {
  func blocks(above line: Int) -> Int { Self.count(boundaries, atOrBelow: line) }

  func height(before line: Int) -> Int {
    let base = unfoldedHeight(before: line)
    return hasFolds ? base - foldedHeight(before: line) : base
  }

  func height(ofLine line: Int) -> Int {
    if hasFolds, fold(containing: line) != nil { return 0 }
    return wrapping?.lines.height(ofLine: line) ?? 1
  }

  func unfoldedHeight(before line: Int) -> Int { wrapping?.lines.height(before: line) ?? line }

  func segments(ofLine line: Int) -> Int { wrapping?.lines.segments(ofLine: line) ?? 1 }

  func clampedTextSegment(_ segment: Int, line: Int) -> Int {
    min(max(0, segment), segments(ofLine: line) - 1)
  }

  func wrap(ofLine line: Int) -> WrappedLine? { wrapping?.lines.wrap(ofLine: line) }

  func y(ofLine line: Int, scale: Double = 1) -> Double {
    Double(height(before: line)) * (lineHeight * scale)
      + (prefix[blocks(above: line)] + bandSpace(beforeLine: line)) * scale
  }

  func y(ofSegment segment: Int, line: Int, scale: Double = 1) -> Double {
    let segment = hasFolds && fold(containing: line) != nil ? 0 : segment
    return y(ofLine: line, scale: scale) + Double(segment) * (lineHeight * scale)
  }

  func top(ofBlock index: Int, scale: Double = 1) -> Double {
    let boundary = boundaries[index]
    return Double(height(before: boundary)) * (lineHeight * scale)
      + (prefix[index] + bandSpace(beforeBoundary: boundary)) * scale
  }

  func unit(ofLine line: Int) -> Double {
    Double(height(before: line))
      + (prefix[blocks(above: line)] + bandSpace(beforeLine: line)) / lineHeight
  }

  func unit(ofBlock index: Int) -> Double {
    let boundary = boundaries[index]
    return Double(height(before: boundary))
      + (prefix[index] + bandSpace(beforeBoundary: boundary)) / lineHeight
  }
}
