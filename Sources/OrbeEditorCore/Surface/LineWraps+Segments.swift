import Foundation

extension LineWraps {
  public struct SegmentRun: Equatable, Sendable {
    public var lines: Int
    public var segments: Int

    public init(lines: Int, segments: Int) {
      self.lines = lines
      self.segments = segments
    }
  }

  public struct SegmentReader {
    private var elements: SummaryTree<Element>.Elements
    private var left = 0
    private var segments = 1

    public init(_ lines: LineWraps, from line: Int) {
      guard line < lines.lineCount else {
        elements = lines.tree.elements(from: lines.tree.count)
        return
      }
      let (index, before) = lines.tree.locate(line, by: \.lines)
      elements = lines.tree.elements(from: index)
      load()
      left -= line - before.lines
    }

    public mutating func read(_ count: Int, into runs: inout [SegmentRun]) {
      guard count > 0, left > 0 else { return }
      var count = count
      var last = runs.popLast() ?? SegmentRun(lines: 0, segments: segments)
      while count > 0, left > 0 {
        let taken = min(count, left)
        if last.segments == segments {
          last.lines += taken
        } else {
          if last.lines > 0 { runs.append(last) }
          last = SegmentRun(lines: taken, segments: segments)
        }
        left -= taken
        count -= taken
        if left == 0 { load() }
      }
      if last.lines > 0 { runs.append(last) }
    }

    private mutating func load() {
      guard let summary = elements.nextSummary() else { return left = 0 }
      left = summary.lines
      segments = summary.lines == 1 ? summary.segments : 1
    }
  }
}
