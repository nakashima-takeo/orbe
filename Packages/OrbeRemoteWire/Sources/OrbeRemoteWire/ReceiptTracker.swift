struct ReceiptTracker {
  typealias Instant = ContinuousClock.Instant

  private struct Volume: Equatable {
    var content = 0
    var terminal = 0

    var total: Int { content + terminal }
  }

  private struct Request {
    let sealedAt: Instant
    let covered: Volume
  }

  private static let window = 64 << 10
  // 残りは、端末の出力が続く間も、ほかの要求と応答がすぐに送れるように空けておく。
  static let terminalWindow = 48 << 10
  private static let requestInterval = Duration.seconds(5)
  private static let longestWait = Duration.seconds(10)
  private static let longestAge = Duration.seconds(20)

  private var sent = Volume()
  private var confirmed = Volume()
  private var unanswered: Request?
  private var nextRequestAt: Instant
  private var freshSince: Instant

  init(startedAt: Instant) {
    nextRequestAt = startedAt
    freshSince = startedAt
  }

  var room: Int { Self.window - (sent.total - confirmed.total) }
  var terminalRoom: Int { min(room, Self.terminalWindow - (sent.terminal - confirmed.terminal)) }
  var isContentConfirmed: Bool { sent.content == confirmed.content }
  var freshUntil: Instant { freshSince + Self.longestAge }
  var deadline: Instant { unanswered.map { $0.sealedAt + Self.longestWait } ?? nextRequestAt }

  func needsRequest(at now: Instant) -> Bool {
    unanswered == nil && (sent != confirmed || now >= nextRequestAt)
  }

  mutating func didSend(_ length: Int) { sent.content += length }

  mutating func didSendTerminal(_ length: Int) { sent.terminal += length }

  mutating func didRequest(at now: Instant) {
    unanswered = Request(sealedAt: now, covered: sent)
    nextRequestAt = now + Self.requestInterval
  }

  mutating func didReceiveReceipt() throws(SecureChannelFailure) {
    guard let request = unanswered else { throw .rejected }
    confirmed = request.covered
    freshSince = request.sealedAt
    unanswered = nil
  }

  func checkReceipt(at now: Instant) throws(SecureChannelFailure) {
    if let unanswered, now >= unanswered.sealedAt + Self.longestWait { throw .timedOut }
  }
}
