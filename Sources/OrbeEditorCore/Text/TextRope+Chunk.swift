extension TextRope {
  public struct Summary: TreeSummary {
    public var utf16: Int
    public var utf8: Int
    public var newlines: Int

    public static let zero = Summary(utf16: 0, utf8: 0, newlines: 0)

    public static func + (lhs: Summary, rhs: Summary) -> Summary {
      Summary(
        utf16: lhs.utf16 + rhs.utf16, utf8: lhs.utf8 + rhs.utf8,
        newlines: lhs.newlines + rhs.newlines)
    }
  }

  struct Chunk: TreeElement {
    let units: ContiguousArray<UInt16>
    let newlines: ContiguousArray<UInt16>
    let newlinesUTF8: ContiguousArray<UInt16>
    let summary: Summary

    init(_ units: ContiguousArray<UInt16>) {
      precondition(units.count <= TextRope.chunkCapacity, "塊は chunkCapacity 単位以下")
      self.units = units
      var newlines = ContiguousArray<UInt16>()
      var newlinesUTF8 = ContiguousArray<UInt16>()
      var utf8 = 0
      for (position, unit) in units.enumerated() {
        if unit == 0x0A {
          newlines.append(UInt16(position))
          newlinesUTF8.append(UInt16(utf8))
        }
        utf8 += Self.utf8Width(unit)
      }
      self.newlines = newlines
      self.newlinesUTF8 = newlinesUTF8
      summary = Summary(utf16: units.count, utf8: utf8, newlines: newlines.count)
    }

    static func utf8Width(_ unit: UInt16) -> Int {
      unit < 0x80 ? 1 : unit < 0x800 || UTF16.isSurrogate(unit) ? 2 : 3
    }

    func newlines(before local: Int) -> Int {
      var low = 0
      var high = newlines.count
      while low < high {
        let mid = (low + high) / 2
        if Int(newlines[mid]) < local { low = mid + 1 } else { high = mid }
      }
      return low
    }
  }
}
