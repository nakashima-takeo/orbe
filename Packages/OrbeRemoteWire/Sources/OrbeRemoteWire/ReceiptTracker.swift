struct ReceiptTracker {
  typealias Instant = ContinuousClock.Instant

  private struct Request {
    let sealedAt: Instant
    let covered: Int
  }

  private static let window = 64 << 10
  private static let requestInterval = Duration.seconds(5)
  private static let longestWait = Duration.seconds(10)
  private static let longestAge = Duration.seconds(20)

  private var sent = 0
  private var confirmed = 0
  private var unanswered: Request?
  private var nextRequestAt: Instant
  private var freshSince: Instant

  init(startedAt: Instant) {
    nextRequestAt = startedAt
    freshSince = startedAt
  }

  var room: Int { Self.window - (sent - confirmed) }
  var isComplete: Bool { sent == confirmed }
  var deadline: Instant { unanswered.map { $0.sealedAt + Self.longestWait } ?? nextRequestAt }

  func needsRequest(at now: Instant) -> Bool {
    unanswered == nil && (!isComplete || now >= nextRequestAt)
  }

  mutating func didSend(_ length: Int) { sent += length }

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

  func checkAge(at now: Instant) throws(SecureChannelFailure) {
    if now > freshSince + Self.longestAge { throw .timedOut }
  }
}
