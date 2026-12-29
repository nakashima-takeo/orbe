enum Grapheme {
  static let reach = 64

  static func cluster(
    containing offset: Int, count: Int, unit: (Int) -> UInt16,
    units: (Range<Int>) -> ContiguousArray<UInt16>
  ) -> Range<Int> {
    guard offset >= 0, offset < count else { return offset..<offset }
    let start = windowStart(before: offset, unit: unit)
    let window = units(start..<min(count, offset + reach))
    var location = start
    for character in String(decoding: window, as: UTF16.self) {
      let end = location + character.utf16.count
      if offset < end { return location..<end }
      location = end
    }
    return offset..<offset + 1
  }

  private static func windowStart(before offset: Int, unit: (Int) -> UInt16) -> Int {
    var start = max(0, offset - reach)
    if start > 0, UTF16.isTrailSurrogate(unit(start)) { start -= 1 }
    while start >= 2, unit(start - 2) == 0xD83C, (0xDDE6...0xDDFF).contains(unit(start - 1)) {
      start -= 2
    }
    return start
  }
}
