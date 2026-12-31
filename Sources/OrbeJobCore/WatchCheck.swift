import Foundation

public struct WatchCheck: Equatable, Sendable {
  private static let lastingFailures = 3

  public private(set) var at: Date
  public let folder: String
  public let succeeded: Bool
  public let exitCode: Int?
  public let reason: String?
  public internal(set) var outputDigest: String?
  public private(set) var failures: Int
  public private(set) var problemSince: Date?
  public internal(set) var isFollowedByRun: Bool

  public init(
    at: Date, folder: String, succeeded: Bool, exitCode: Int? = nil, reason: String? = nil,
    outputDigest: String? = nil, failures: Int = 0, problemSince: Date? = nil,
    isFollowedByRun: Bool = false
  ) {
    self.at = at
    self.folder = folder
    self.succeeded = succeeded
    self.exitCode = exitCode
    self.reason = reason
    self.outputDigest = outputDigest
    self.failures = failures
    self.problemSince = failures < Self.lastingFailures ? nil : problemSince ?? at
    self.isFollowedByRun = isFollowedByRun
  }

  mutating func countFailure(after previous: WatchCheck?) {
    failures = (previous?.failures ?? 0) + 1
    problemSince = failures < Self.lastingFailures ? nil : previous?.problemSince ?? at
  }

  mutating func clamp(to now: Date) {
    at = min(at, now)
    problemSince = problemSince.map { min($0, now) }
  }

  public static func payload(output: String, json: JSONValue?) -> JSONValue? {
    var fields: [String: JSONValue] = ["output": .string(output)]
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

  public func lastCheck(in folder: String) -> WatchCheck? {
    lastCheck.flatMap { $0.folder == folder ? $0 : nil }
  }

  public mutating func discardPending(notFrom folder: String) {
    if lastCheck != nil, lastCheck(in: folder) == nil { pending = nil }
  }

  public func nextCheck(
    by rules: EventRules, in folder: String, now: Date, isAfterRun: Bool
  ) -> Date? {
    guard stop == nil, case .watchCommand(_, let interval, _, _) = rules.source else { return nil }
    let lastCheck = lastCheck(in: folder)
    let gap = isAfterRun ? Self.gapAfterRun : TimeInterval(interval)
    let ready = max(lastCheck.map { $0.at + gap } ?? now, now)
    if isAfterRun, rules.skipsDuringRun, lastCheck != nil { return ready }
    return rules.hours.nextOpening(from: ready)
  }

  public mutating func noteRun() { lastCheck?.isFollowedByRun = true }

  public mutating func record(_ check: WatchCheck, on condition: EventSource.WatchCondition) -> Bool
  {
    let previous = lastCheck(in: check.folder)
    var check = check
    if !check.succeeded { check.outputDigest = previous?.outputDigest }
    if !condition.isKnown(from: check) { check.countFailure(after: previous) }
    if !condition.isBasis(check) { check.isFollowedByRun = previous?.isFollowedByRun ?? false }
    lastCheck = check
    guard check.succeeded else { return false }
    return switch condition {
    case .outputChanged: previous?.outputDigest.map { $0 != check.outputDigest } ?? false
    case .succeeded: previous?.succeeded != true
    }
  }
}
