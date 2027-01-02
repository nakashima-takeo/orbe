import Foundation

struct ByteQueue {
  private var bytes = Data()
  private var start = 0

  var count: Int { bytes.count - start }

  mutating func append(_ added: Data) { bytes.append(added) }

  mutating func take(_ length: Int) -> Data? {
    guard length <= count else { return nil }
    let taken = bytes.subdata(in: start..<start + length)
    start += length
    if start >= count {
      bytes.removeSubrange(..<start)
      start = 0
    }
    return taken
  }
}

struct MessageReader {
  private var received = ByteQueue()
  private var length: Int?

  mutating func append(_ bytes: Data) { received.append(bytes) }

  mutating func take(_ length: Int) -> Data? { received.take(length) }

  mutating func message(of lengths: ClosedRange<Int>) throws(SecureChannelFailure) -> Data? {
    if length == nil, let header = received.take(2) {
      length = Int(header[0]) << 8 | Int(header[1])
    }
    guard let length else { return nil }
    guard lengths.contains(length) else { throw .rejected }
    guard let message = received.take(length) else { return nil }
    self.length = nil
    return message
  }
}

extension Data {
  var withLength: Data { Data([UInt8(count >> 8), UInt8(count & 0xFF)]) + self }
}
