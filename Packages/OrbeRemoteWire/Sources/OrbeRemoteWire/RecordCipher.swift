import Foundation

enum RecordKind: UInt8 {
  case content
  case receiptRequest
  case receipt
  case terminal
}

struct RecordSealer: ~Copyable {
  static let longestBody = RecordOpener.lengths.upperBound - RecordOpener.lengths.lowerBound

  private var cipher: NoiseCipherState

  init(_ cipher: consuming NoiseCipherState) {
    self.cipher = cipher
  }

  mutating func seal(
    _ kind: RecordKind, _ body: Data = Data()
  ) throws(SecureChannelFailure) -> Data {
    try cipher.encrypt(Data([kind.rawValue]) + body, authenticating: Data())
  }
}

struct RecordOpener: ~Copyable {
  static let lengths = 1 + NoiseCipherState.tagLength...Int(UInt16.max)

  private var cipher: NoiseCipherState

  init(_ cipher: consuming NoiseCipherState) {
    self.cipher = cipher
  }

  mutating func open(
    _ message: Data
  ) throws(SecureChannelFailure) -> (kind: RecordKind, body: Data) {
    let plaintext = try cipher.decrypt(message, authenticating: Data())
    guard let kind = plaintext.first.flatMap(RecordKind.init) else { throw .rejected }
    switch kind {
    case .content, .terminal: break
    case .receiptRequest, .receipt: guard plaintext.count == 1 else { throw .rejected }
    }
    return (kind, Data(plaintext.dropFirst()))
  }
}
