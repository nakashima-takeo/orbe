import Foundation

public struct Frame: Equatable, Sendable {
  public static let payloadLimit = 4 * 1024 * 1024
  static let headerSize = 5
  private static let chunkSize = 1024 * 1024

  public let kind: UInt8
  public let payload: [UInt8]

  public init(kind: UInt8, payload: [UInt8]) {
    self.kind = kind
    self.payload = payload
  }

  static func chunks(kind: UInt8, _ bytes: [UInt8]) -> [Frame] {
    guard bytes.count > chunkSize else {
      return bytes.isEmpty ? [] : [Frame(kind: kind, payload: bytes)]
    }
    return stride(from: 0, to: bytes.count, by: chunkSize).map {
      Frame(kind: kind, payload: Array(bytes[$0..<min($0 + chunkSize, bytes.count)]))
    }
  }

  var encoded: [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(Self.headerSize + payload.count)
    bytes.append(kind)
    withUnsafeBytes(of: UInt32(payload.count).littleEndian) { bytes += $0 }
    bytes += payload
    return bytes
  }
}

final class FrameReader {
  struct PayloadTooLarge: Error {}

  private static let usualCapacity = 256 * 1024

  private var buffer = UnsafeMutableRawBufferPointer.allocate(
    byteCount: usualCapacity, alignment: 1)
  private var unread = 0..<0

  deinit {
    buffer.deallocate()
  }

  func fill(from descriptor: Int32) -> Int {
    let count = read(
      descriptor, buffer.baseAddress! + unread.upperBound, buffer.count - unread.upperBound)
    if count > 0 { unread = unread.lowerBound..<(unread.upperBound + count) }
    return count
  }

  func next() throws(PayloadTooLarge) -> Frame? {
    guard unread.count >= Frame.headerSize else {
      makeRoom(for: Frame.headerSize)
      return nil
    }
    let header = unread.lowerBound
    let length = Int(
      UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: header + 1, as: UInt32.self)))
    guard length <= Frame.payloadLimit else { throw PayloadTooLarge() }
    let payload = header + Frame.headerSize
    guard payload + length <= unread.upperBound else {
      makeRoom(for: Frame.headerSize + length)
      return nil
    }
    unread = (payload + length)..<unread.upperBound
    return Frame(kind: buffer[header], payload: Array(buffer[payload..<(payload + length)]))
  }

  private func makeRoom(for size: Int) {
    let rest = UnsafeRawBufferPointer(rebasing: buffer[unread])
    let capacity = max(size, Self.usualCapacity)
    if capacity != buffer.count {
      let resized = UnsafeMutableRawBufferPointer.allocate(byteCount: capacity, alignment: 1)
      resized.copyMemory(from: rest)
      buffer.deallocate()
      buffer = resized
    } else if unread.lowerBound > 0 {
      buffer.copyMemory(from: rest)
    }
    unread = 0..<rest.count
  }
}
