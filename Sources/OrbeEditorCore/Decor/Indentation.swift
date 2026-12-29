import Foundation

public struct Indentation: Equatable, Sendable {
  public var unit: Int
  public var usesTabs: Bool

  public init(unit: Int, usesTabs: Bool) {
    self.unit = unit
    self.usesTabs = usesTabs
  }

  private static let candidates = [2, 4, 8]
  public static let fallback = Indentation(unit: 4, usesTabs: false)

  public static func detect(in units: some Sequence<UInt16>) -> Indentation {
    var scan = Scan()
    for unit in units { scan.read(unit) }
    scan.endLine()
    let unit =
      scan.counts.max { a, b in a.value < b.value || (a.value == b.value && a.key > b.key) }?.key
      ?? fallback.unit
    return Indentation(unit: unit, usesTabs: scan.tabLines > scan.spaceLines)
  }

  private struct Scan {
    var counts: [Int: Int] = [:]
    var tabLines = 0
    var spaceLines = 0
    private var previous: Int?
    private var spaces = 0
    private var countingSpaces = true
    private var leading = true
    private var startsWithTab = false
    private var leadingTab = false
    private var blank = true
    private var length = 0

    mutating func read(_ unit: UInt16) {
      guard unit != 0x0A else {
        endLine()
        return
      }
      if length == 0, unit == 0x09 { startsWithTab = true }
      length += 1
      if unit != 0x20 && unit != 0x09 && unit != 0x0D { blank = false }
      if countingSpaces {
        if unit == 0x20 { spaces += 1 } else { countingSpaces = false }
      }
      guard leading else { return }
      if unit == 0x09 {
        leadingTab = true
      } else if unit != 0x20 {
        leading = false
      }
    }

    mutating func endLine() {
      defer {
        spaces = 0
        countingSpaces = true
        leading = true
        startsWithTab = false
        leadingTab = false
        blank = true
        length = 0
      }
      guard length > 0, !blank else { return }
      if leadingTab {
        tabLines += 1
      } else if spaces > 1 {
        spaceLines += 1
      }
      guard !startsWithTab else {
        previous = nil
        return
      }
      if let previous, candidates.contains(abs(spaces - previous)) {
        counts[abs(spaces - previous), default: 0] += 1
      }
      previous = spaces
    }
  }
}
