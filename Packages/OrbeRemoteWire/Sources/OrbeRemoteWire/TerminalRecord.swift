import Foundation

struct TerminalRecord {
  static let headerLength = 5
  static let longestContent = ReceiptTracker.terminalWindow - headerLength

  let stream: TerminalStreamID
  let kind: UInt8
  let content: Data

  init(_ message: some TerminalMessage, on stream: TerminalStreamID) {
    self.stream = stream
    (kind, content) = message.encoded
  }

  init?(_ body: Data) {
    guard body.count >= Self.headerLength else { return nil }
    let header = Array(body.prefix(Self.headerLength))
    stream = TerminalStreamID(rawValue: header.dropLast().reduce(0) { $0 << 8 | UInt32($1) })
    kind = header[Self.headerLength - 1]
    content = Data(body.dropFirst(Self.headerLength))
  }

  var body: Data {
    withUnsafeBytes(of: stream.rawValue.bigEndian) { Data($0) } + [kind] + content
  }
}
