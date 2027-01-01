import Dispatch
import Foundation

public struct SecureSession: Sendable {
  public let registrationId: Data
  public let peerKey: PeerPublicKey
  let handshakeHash: Data
  public let linkSecret: RegistrationSecret?
}

public struct ReceivedContent: Sendable {
  public let bytes: Data
  public let validUntil: ContinuousClock.Instant
}

public final class SecureChannel {
  private static let longestQueue = 8 << 20

  private let queue: DispatchQueue
  private let agreed: SecureSession
  private let now: () -> ContinuousClock.Instant
  private var sealer: RecordSealer
  private var opener: RecordOpener
  private var reader: MessageReader
  private var waiting = WaitingContent()
  private var output: Data
  private var holdsReceipt = false
  private var receipts: ReceiptTracker
  private var failure: SecureChannelFailure?

  init(
    session: SecureSession, sealer: consuming RecordSealer, opener: consuming RecordOpener,
    unread reader: MessageReader, output: Data, startedAt: ContinuousClock.Instant,
    queue: DispatchQueue, now: @escaping () -> ContinuousClock.Instant
  ) throws(SecureChannelFailure) {
    self.queue = queue
    agreed = session
    self.sealer = sealer
    self.opener = opener
    self.reader = reader
    self.output = output
    self.now = now
    receipts = ReceiptTracker(startedAt: startedAt)
    try flush()
  }

  public var session: SecureSession {
    dispatchPrecondition(condition: .onQueue(queue))
    return agreed
  }

  public var deadline: ContinuousClock.Instant {
    dispatchPrecondition(condition: .onQueue(queue))
    return min(receipts.deadline, waiting.deadline ?? receipts.deadline)
  }

  public var isDelivered: Bool {
    dispatchPrecondition(condition: .onQueue(queue))
    return waiting.count == 0 && receipts.isComplete
  }

  public func append(_ received: Data) {
    dispatchPrecondition(condition: .onQueue(queue))
    if failure == nil { reader.append(received) }
  }

  public func next() throws(SecureChannelFailure) -> ReceivedContent? { try run(readContent) }

  public func send(
    _ content: Data, sealedBy deadline: ContinuousClock.Instant? = nil
  ) throws(SecureChannelFailure) {
    try run { () throws(SecureChannelFailure) in
      waiting.append(content, sealedBy: deadline)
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
    dispatchPrecondition(condition: .onQueue(queue))
    defer { (output, holdsReceipt) = (Data(), false) }
    return output
  }

  private func run<Value>(
    _ work: () throws(SecureChannelFailure) -> Value
  ) throws(SecureChannelFailure) -> Value {
    dispatchPrecondition(condition: .onQueue(queue))
    if let failure { throw failure }
    do {
      return try work()
    } catch {
      failure = error
      (reader, waiting, output) = (MessageReader(), WaitingContent(), Data())
      throw error
    }
  }

  private func readContent() throws(SecureChannelFailure) -> ReceivedContent? {
    while let message = try reader.message(of: RecordOpener.lengths) {
      let time = now()
      try receipts.checkReceipt(at: time)
      let validUntil = receipts.freshUntil
      guard time <= validUntil else { throw .timedOut }
      let record = try opener.open(message)
      switch record.kind {
      case .content: return ReceivedContent(bytes: record.body, validUntil: validUntil)
      case .receiptRequest:
        // 正しい相手は、前の応答を受け取るまで次を求めない。
        guard !holdsReceipt else { throw .rejected }
        try seal(.receipt)
        holdsReceipt = true
      case .receipt:
        try receipts.didReceiveReceipt()
        try flush()
      }
    }
    return nil
  }

  private func flush() throws(SecureChannelFailure) {
    while true {
      if let deadline = waiting.deadline, now() >= deadline { throw .timedOut }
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

extension SecureSession: SecretHolding {}
extension ReceivedContent: SecretHolding {}
extension SecureChannel: SecretHolding {}
