import Foundation

public enum MisfirePolicy: Equatable, Sendable {
  case skip
  case coalesceLatest
  case within(seconds: Int)
  case catchUpAll

  public var waitsForPreviousRun: Bool { self == .catchUpAll }

  private static let onTime: TimeInterval = 60

  public func starts(due: [Date], now: Date) -> [Date] {
    guard let latest = due.last else { return [] }
    let delay = now.timeIntervalSince(latest)
    let onTime = delay < Self.onTime
    switch self {
    case .skip: return onTime ? [latest] : []
    case .coalesceLatest: return [latest]
    case .within(let seconds): return onTime || delay <= TimeInterval(seconds) ? [latest] : []
    case .catchUpAll: return due
    }
  }
}
