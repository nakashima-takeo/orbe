import Foundation

public struct SecureSession: Sendable {
  public let registrationId: Data
  public let peerKey: PeerPublicKey
  public let handshakeHash: Data
  public let linkSecret: RegistrationSecret?
}

public final class SecureChannel {
  private static let longestQueue = 8 << 20

  public let session: SecureSession
  private let now: () -> ContinuousClock.Instant
  private var sealer: RecordSealer
  private var opener: RecordOpener
  private var reader: MessageReader
  private var waiting = ByteQueue()
  private var output: Data
  private var receipts: ReceiptTracker
  private var failure: SecureChannelFailure?

  init(
    session: SecureSession, sealer: consuming RecordSealer, opener: consuming RecordOpener,
    unread reader: MessageReader, output: Data, startedAt: ContinuousClock.Instant,
    now: @escaping () -> ContinuousClock.Instant
  ) throws(SecureChannelFailure) {
    self.session = session
    self.sealer = sealer
    self.opener = opener
    self.reader = reader
    self.output = output
    self.now = now
    receipts = ReceiptTracker(startedAt: startedAt)
    try flush()
  }

  public var deadline: ContinuousClock.Instant { receipts.deadline }
  public var isDelivered: Bool { waiting.count == 0 && receipts.isComplete }

  public func append(_ received: Data) { reader.append(received) }

  public func next() throws(SecureChannelFailure) -> Data? { try run(readContent) }

  public func send(_ content: Data) throws(SecureChannelFailure) {
    try run { () throws(SecureChannelFailure) in
      waiting.append(content)
      try flush()
      guard waiting.count <= Self.longestQueue else { throw .tooMuchWaiting }
    }
  }

  public func advance() throws(SecureChannelFailure) {
    try run { () throws(SecureChannelFailure) in
      try receipts.checkReceipt(at: now())
      try flush()
    }
  }

  public func takeOutput() -> Data {
    defer { output = Data() }
    return output
  }

  private func run<Value>(
    _ work: () throws(SecureChannelFailure) -> Value
  ) throws(SecureChannelFailure) -> Value {
    if let failure { throw failure }
    do {
      return try work()
    } catch {
      failure = error
      output = Data()
      throw error
    }
  }

  private func readContent() throws(SecureChannelFailure) -> Data? {
    while let message = try reader.message(of: RecordOpener.lengths) {
      let time = now()
      try receipts.checkReceipt(at: time)
      try receipts.checkAge(at: time)
      let record = try opener.open(message)
      switch record.kind {
      case .content: return record.body
      case .receiptRequest: try seal(.receipt)
      case .receipt:
        try receipts.didReceiveReceipt()
        try flush()
      }
    }
    return nil
  }

  private func flush() throws(SecureChannelFailure) {
    while true {
      let length = min(waiting.count, receipts.room, RecordSealer.longestBody)
      guard length > 0, let body = waiting.take(length) else { break }
      try seal(.content, body)
      receipts.didSend(length)
    }
    let time = now()
    guard receipts.needsRequest(at: time) else { return }
    try seal(.receiptRequest)
    receipts.didRequest(at: time)
  }

  private func seal(_ kind: RecordKind, _ body: Data = Data()) throws(SecureChannelFailure) {
    output += try sealer.seal(kind, body).withLength
  }
}

extension SecureChannel: SecretHolding {}
