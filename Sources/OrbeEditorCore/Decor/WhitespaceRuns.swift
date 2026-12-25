import Foundation

public enum WhitespaceRuns {
  @inlinable public static func runs(in units: some Sequence<UInt16>) -> [Range<Int>] {
    var result: [Range<Int>] = []
    var count = 0
    var start: Int?
    var beforeCR: Range<Int>?
    for unit in units {
      beforeCR = nil
      if unit == 0x20 {
        if start == nil { start = count }
      } else if let from = start {
        let run = from..<count
        if from == 0 || run.count >= 2 {
          result.append(run)
        } else if unit == 0x0D {
          beforeCR = run
        }
        start = nil
      }
      count += 1
    }
    if let from = start { result.append(from..<count) }
    if let run = beforeCR { result.append(run) }
    return result
  }
}
