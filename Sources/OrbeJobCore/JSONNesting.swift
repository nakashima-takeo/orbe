import Foundation

public enum JSONNesting {
  // JSONSerialization は 512 段まで再帰し、512 KB のスタックを 470 段で使い切る。
  public static let longest = 128

  public static func isWithin(_ limit: Int, _ json: Data) -> Bool {
    guard !json.contains(0) else { return false }
    var nest = 0
    for byte in BytesOutsideStrings(json: json) {
      switch byte {
      case UInt8(ascii: "["), UInt8(ascii: "{"): nest += 1
      case UInt8(ascii: "]"), UInt8(ascii: "}"): nest -= 1
      default: continue
      }
      guard nest <= limit else { return false }
    }
    return true
  }

  struct BytesOutsideStrings: Sequence, IteratorProtocol {
    private var bytes: Data.Iterator

    init(json: Data) {
      bytes = json.makeIterator()
    }

    mutating func next() -> UInt8? {
      while let byte = bytes.next() {
        guard byte == UInt8(ascii: "\"") else { return byte }
        skipString()
      }
      return nil
    }

    private mutating func skipString() {
      while let byte = bytes.next(), byte != UInt8(ascii: "\"") {
        if byte == UInt8(ascii: "\\") { _ = bytes.next() }
      }
    }
  }
}
