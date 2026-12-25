import Foundation

struct StepOutput: Equatable, Sendable {
  static let limit = 262_144

  let text: String
  let isTruncated: Bool

  init(_ text: String, isTruncated: Bool = false) {
    let excess = text.utf8.count - Self.limit
    guard excess > 0 else {
      self.text = text
      self.isTruncated = isTruncated
      return
    }
    let cut = text.utf8.index(text.startIndex, offsetBy: excess)
    let start = String.Index(cut, within: text) ?? text.index(after: cut)
    self.text = String(text[start...])
    self.isTruncated = true
  }
}

extension StepOutput {
  init(_ captured: BackgroundProcess.Captured, isRunning: Bool = false) {
    var bytes =
      captured.truncated ? captured.data.drop { $0 & 0xC0 == 0x80 } : captured.data[...]
    if isRunning { bytes.removeLast(Self.unfinishedBytes(of: bytes)) }
    // swiftlint:disable:next optional_data_string_conversion
    var text = String(decoding: bytes, as: UTF8.self)
    while let last = text.last, ["\n", "\r\n"].contains(last) { text.removeLast() }
    self.init(text, isTruncated: captured.truncated)
  }

  private static func unfinishedBytes(of bytes: Data) -> Int {
    guard let start = bytes.suffix(3).lastIndex(where: { $0 & 0xC0 != 0x80 }) else { return 0 }
    let head = bytes[start...]
    let length =
      switch bytes[start] {
      case 0xC2...0xDF: 2
      case 0xE0...0xEF: 3
      case 0xF0...0xF4: 4
      default: 1
      }
    guard head.count < length else { return 0 }
    let isUnfinished = [0x80, 0xBF].contains { (next: UInt8) in
      let filled = head + Data(repeating: next, count: length - head.count)
      return String(data: filled, encoding: .utf8) != nil
    }
    return isUnfinished ? head.count : 0
  }
}
