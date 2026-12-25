import Foundation

public struct WatchCheck: Equatable, Sendable {
  public internal(set) var at: Date
  public let succeeded: Bool
  public let exitCode: Int?
  public let reason: String?
  public internal(set) var outputDigest: String?
  public internal(set) var failures: Int
  public internal(set) var isFollowedByRun: Bool

  public init(
    at: Date, succeeded: Bool, exitCode: Int? = nil, reason: String? = nil,
    outputDigest: String? = nil, failures: Int = 0, isFollowedByRun: Bool = false
  ) {
    self.at = at
    self.succeeded = succeeded
    self.exitCode = exitCode
    self.reason = reason
    self.outputDigest = outputDigest
    self.failures = failures
    self.isFollowedByRun = isFollowedByRun
  }

  public static func payload(output: String, json: JSONValue?, exitCode: Int) -> JSONValue? {
    var fields: [String: JSONValue] = [
      "output": .string(output), "exitCode": .number(Decimal(exitCode)),
    ]
    fields["json"] = json
    let payload = JSONValue.object(fields)
    return payload.fits() ? payload : nil
  }
}

extension EventSource.WatchCondition {
  fileprivate func isKnown(from check: WatchCheck) -> Bool {
    switch self {
    case .outputChanged: check.succeeded
    case .succeeded: check.succeeded || check.exitCode.map { $0 != 0 } == true
    }
  }

  public func isBasis(_ check: WatchCheck) -> Bool {
    switch self {
    case .outputChanged: check.succeeded
    case .succeeded: true
    }
  }
}

extension EventTriggerState {
  private static let gapAfterRun: TimeInterval = 10

  public func nextCheck(by rules: EventRules, now: Date, isAfterRun: Bool) -> Date? {
    guard stop == nil, case .watchCommand(_, let interval, _, _) = rules.source else { return nil }
    let gap = isAfterRun ? Self.gapAfterRun : TimeInterval(interval)
    let ready = max(lastCheck.map { $0.at + gap } ?? now, now)
    if isAfterRun, rules.skipsDuringRun, lastCheck != nil { return ready }
    return rules.hours.nextOpening(from: ready)
  }

  public mutating func noteRun() { lastCheck?.isFollowedByRun = true }

  public mutating func record(_ check: WatchCheck, on condition: EventSource.WatchCondition) -> Bool
  {
    let previous = lastCheck
    var check = check
    if !check.succeeded { check.outputDigest = previous?.outputDigest }
    if !condition.isKnown(from: check) { check.failures = (previous?.failures ?? 0) + 1 }
    if !condition.isBasis(check) { check.isFollowedByRun = previous?.isFollowedByRun ?? false }
    lastCheck = check
    guard check.succeeded else { return false }
    return switch condition {
    case .outputChanged: previous?.outputDigest.map { $0 != check.outputDigest } ?? false
    case .succeeded: previous?.succeeded != true
    }
  }
}
