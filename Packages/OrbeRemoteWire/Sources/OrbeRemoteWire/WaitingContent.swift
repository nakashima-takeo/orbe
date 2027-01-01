import Foundation

struct WaitingContent {
  private struct Limit {
    let end: Int
    let deadline: ContinuousClock.Instant
  }

  private var bytes = ByteQueue()
  private var takenCount = 0
  private var limits: [Limit] = []

  var count: Int { bytes.count }
  var deadline: ContinuousClock.Instant? { limits.map(\.deadline).min() }

  mutating func append(_ content: Data, sealedBy deadline: ContinuousClock.Instant?) {
    bytes.append(content)
    if let deadline { limits.append(Limit(end: takenCount + count, deadline: deadline)) }
  }

  mutating func take(_ length: Int) -> Data? {
    guard let taken = bytes.take(length) else { return nil }
    takenCount += length
    limits.removeAll { $0.end <= takenCount }
    return taken
  }
}
