import Foundation

struct LineBuffer {
  private static let longest = 8 << 20

  private var bytes = Data()
  private var scanned = 0

  var isTooLong: Bool { bytes.count > Self.longest }

  mutating func append(_ more: Data) { bytes.append(more) }

  mutating func next() -> Data? {
    guard let end = bytes[(bytes.startIndex + scanned)...].firstIndex(of: 0x0A) else {
      scanned = bytes.count
      return nil
    }
    let line = bytes.subdata(in: bytes.startIndex..<end)
    bytes.removeSubrange(bytes.startIndex...end)
    scanned = 0
    return line
  }
}
