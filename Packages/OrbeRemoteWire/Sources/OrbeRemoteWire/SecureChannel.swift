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

public struct ReceivedTerminal<Message: Sendable>: Sendable {
  public let stream: TerminalStreamID
  public let message: Message
  public let validUntil: ContinuousClock.Instant
}

public enum Received<Message: Sendable>: Sendable {
  case content(ReceivedContent)
  case terminal(ReceivedTerminal<Message>)
}

public final class SecureChannel {
  private struct ReadRecord {
    let kind: RecordKind
    let body: Data
    let validUntil: ContinuousClock.Instant

    var content: ReceivedContent { ReceivedContent(bytes: body, validUntil: validUntil) }
  }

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
  private var terminals = TerminalStreamTable()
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
    return waiting.count == 0 && receipts.isContentConfirmed
  }

  // 今すぐ送れる端末の中身の長さ。本文の送り残しがある間は、本文が送れる量を使い切っているので 0 になる。
  public var terminalRoom: Int {
    dispatchPrecondition(condition: .onQueue(queue))
    return failure == nil ? max(0, receipts.terminalRoom - TerminalRecord.headerLength) : 0
  }

  public func append(_ received: Data) {
    dispatchPrecondition(condition: .onQueue(queue))
    if failure == nil { reader.append(received) }
  }

  // 端末を開いた接続では、next(including:) を使う。
  public func next() throws(SecureChannelFailure) -> ReceivedContent? {
    try run { () throws(SecureChannelFailure) in
      guard let record = try readRecord() else { return nil }
      guard record.kind == .content else { throw .rejected }
      return record.content
    }
  }

  public func next(
    including _: TerminalRequest.Type
  ) throws(SecureChannelFailure) -> Received<TerminalRequest>? { try nextMessage() }

  public func next(
    including _: TerminalUpdate.Type
  ) throws(SecureChannelFailure) -> Received<TerminalUpdate>? { try nextMessage() }

  public func send(
    _ content: Data, sealedBy deadline: ContinuousClock.Instant? = nil
  ) throws(SecureChannelFailure) {
    try run { () throws(SecureChannelFailure) in
      waiting.append(content, sealedBy: deadline)
      try flush()
      guard waiting.count <= Self.longestQueue else { throw .tooMuchWaiting }
    }
  }

  // open_terminal の要求に載せる番号を作る。相手がその動詞を許していなければ nil。
  public func openTerminal(allowedBy hello: HelloReply) -> TerminalStreamID? {
    dispatchPrecondition(condition: .onQueue(queue))
    return hello.allowsTerminals ? terminals.request() : nil
  }

  // この後すぐに、最初の知らせを送る。開いた側は、それを受け取るまで何も送れない。
  public func acceptTerminal(_ request: OpenTerminalRequest) throws(SecureChannelFailure) {
    try run { () throws(SecureChannelFailure) in try terminals.accept(request.stream) }
  }

  // open_terminal を断られた番号を閉じる。
  public func discardTerminal(_ stream: TerminalStreamID) {
    dispatchPrecondition(condition: .onQueue(queue))
    terminals.close(stream)
  }

  // false なら、まだ送っていない。送る側が持ち続け、次に何かを受け取った後に渡し直す。
  public func send(
    _ request: TerminalRequest, on stream: TerminalStreamID,
    sealedBy deadline: ContinuousClock.Instant
  ) throws(SecureChannelFailure) -> Bool {
    try sendMessage(request, on: stream, sealedBy: deadline)
  }

  public func send(
    _ update: TerminalUpdate, on stream: TerminalStreamID
  ) throws(SecureChannelFailure) -> Bool {
    try sendMessage(update, on: stream, sealedBy: nil)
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

  private func nextMessage<Message: TerminalMessage>()
    throws(SecureChannelFailure) -> Received<Message>?
  {
    try run { () throws(SecureChannelFailure) in
      while let record = try readRecord() {
        if record.kind == .content { return .content(record.content) }
        if let received: ReceivedTerminal<Message> = try readTerminal(record) {
          return .terminal(received)
        }
      }
      return nil
    }
  }

  private func readTerminal<Message: TerminalMessage>(
    _ record: ReadRecord
  ) throws(SecureChannelFailure) -> ReceivedTerminal<Message>? {
    guard let terminal = TerminalRecord(record.body), terminals.isUsed(terminal.stream) else {
      throw .rejected
    }
    // 閉じる知らせと入れ違いに届いた中身は、行き先が無い。
    guard terminals.isOpen(terminal.stream) else { return nil }
    terminals.didReceive(on: terminal.stream)
    guard let message = try Message.decode(kind: terminal.kind, terminal.content) else {
      return nil
    }
    try terminals.didExchange(message.effect, on: terminal.stream)
    return ReceivedTerminal(
      stream: terminal.stream, message: message, validUntil: record.validUntil)
  }

  private func readRecord() throws(SecureChannelFailure) -> ReadRecord? {
    while let message = try reader.message(of: RecordOpener.lengths) {
      let time = now()
      try receipts.checkReceipt(at: time)
      let validUntil = receipts.freshUntil
      guard time <= validUntil else { throw .timedOut }
      let record = try opener.open(message)
      switch record.kind {
      case .content, .terminal:
        return ReadRecord(kind: record.kind, body: record.body, validUntil: validUntil)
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

  private func sendMessage(
    _ message: some TerminalMessage, on stream: TerminalStreamID,
    sealedBy deadline: ContinuousClock.Instant?
  ) throws(SecureChannelFailure) -> Bool {
    try run { () throws(SecureChannelFailure) in
      guard terminals.isOpen(stream) else { return true }
      if let deadline, now() >= deadline { throw .timedOut }
      guard terminals.isAccepted(stream) else { return false }
      let record = TerminalRecord(message, on: stream)
      guard record.content.count <= TerminalRecord.longestContent else { throw .tooMuchWaiting }
      let body = record.body
      // 閉じる知らせは、番号ごとに 1 つだけなので、空きが無くても送る。待たせると、その間に届いた操作を受け付ける。
      guard body.count <= receipts.terminalRoom || message.effect == .close else { return false }
      try terminals.didExchange(message.effect, on: stream)
      try seal(.terminal, body)
      receipts.didSendTerminal(body.count)
      try requestReceipt()
      return true
    }
  }

  private func flush() throws(SecureChannelFailure) {
    while true {
      if let deadline = waiting.deadline, now() >= deadline { throw .timedOut }
      let length = min(waiting.count, receipts.room, RecordSealer.longestBody)
      guard length > 0, let body = waiting.take(length) else { break }
      try seal(.content, body)
      receipts.didSend(length)
    }
    try requestReceipt()
  }

  private func requestReceipt() throws(SecureChannelFailure) {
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
extension ReceivedTerminal: SecretHolding {}
extension Received: SecretHolding {}
extension SecureChannel: SecretHolding {}
