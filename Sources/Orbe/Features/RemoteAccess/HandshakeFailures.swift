import Foundation

// 鍵交換の失敗が続く登録を、しばらく受け付けない。
struct HandshakeFailures {
  private struct Suspension {
    var length: TimeInterval
    var end: TimerClock.Instant
  }

  private struct Record {
    var mismatchCount = 0
    var interruptions: [TimerClock.Instant] = []
    var suspension: Suspension?
  }

  private static let mismatchLimit = 3
  private static let interruptionLimit = 30
  private static let interruptionInterval: TimeInterval = 60
  private static let firstSuspension: TimeInterval = 30
  private static let longestSuspension: TimeInterval = 10 * 60

  private var records: [Data: Record] = [:]

  // 受け付けるかどうか、または失敗が続いているとみなすかどうかが変わったら true を返す。
  mutating func add(
    _ outcome: RemoteChannel.HandshakeOutcome, of registrationId: Data,
    at now: TimerClock.Instant
  ) -> Bool {
    guard outcome != .succeeded else {
      return records.removeValue(forKey: registrationId)?.suspension != nil
    }
    guard !isSuspended(registrationId, at: now) else { return false }
    var record = records[registrationId] ?? Record()
    defer { records[registrationId] = record }
    switch outcome {
    case .mismatched: record.mismatchCount += 1
    case .interrupted:
      record.interruptions.removeAll { now - $0 >= Self.interruptionInterval }
      record.interruptions.append(now)
    case .succeeded: break
    }
    guard
      record.mismatchCount >= Self.mismatchLimit
        || record.interruptions.count >= Self.interruptionLimit
    else { return false }
    let length = record.suspension.map { min($0.length * 2, Self.longestSuspension) }
    let suspension = length ?? Self.firstSuspension
    record = Record(suspension: Suspension(length: suspension, end: now + suspension))
    return true
  }

  mutating func forgetAll(except registrationIds: some Collection<Data>) {
    records = records.filter { registrationIds.contains($0.key) }
  }

  func isSuspended(_ registrationId: Data, at now: TimerClock.Instant) -> Bool {
    records[registrationId]?.suspension.map { now < $0.end } ?? false
  }

  // 受け付けを再開しても、次に成功するまでは続いているとみなす。
  func areRepeated(_ registrationId: Data) -> Bool { records[registrationId]?.suspension != nil }

  func nextResumption(after now: TimerClock.Instant) -> TimerClock.Instant? {
    records.values.compactMap(\.suspension?.end).filter { now < $0 }.min()
  }
}
