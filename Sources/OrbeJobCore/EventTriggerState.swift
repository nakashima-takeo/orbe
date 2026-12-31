import Foundation

public struct PendingEvent: Equatable, Sendable {
  public internal(set) var firstAt: Date
  public internal(set) var lastAt: Date
  public let payload: JSONValue
  public let mayBeOwnChange: Bool

  public init(firstAt: Date, lastAt: Date, payload: JSONValue, mayBeOwnChange: Bool) {
    self.firstAt = firstAt
    self.lastAt = lastAt
    self.payload = payload
    self.mayBeOwnChange = mayBeOwnChange
  }
}

public struct EventTriggerState: Equatable, Sendable {
  public struct Stop: Equatable, Sendable {
    public let at: Date
    public let reason: String

    public init(at: Date, reason: String) {
      self.at = at
      self.reason = reason
    }
  }

  public struct ConditionError: Equatable, Sendable {
    public internal(set) var at: Date
    public let reason: String

    public init(at: Date, reason: String) {
      self.at = at
      self.reason = reason
    }
  }

  public struct Repeats: Equatable, Sendable {
    public let count: Int
    public internal(set) var since: Date

    public init(count: Int, since: Date) {
      self.count = count
      self.since = since
    }
  }

  public private(set) var stop: Stop?
  public private(set) var launchedAt: Date?
  public internal(set) var pending: PendingEvent?
  public private(set) var repeats: Repeats?
  public private(set) var conditionError: ConditionError?
  public internal(set) var lastCheck: WatchCheck?

  private var recentLaunches: [Date] = []

  public init(
    stop: Stop? = nil, launchedAt: Date? = nil, pending: PendingEvent? = nil,
    repeats: Repeats? = nil, conditionError: ConditionError? = nil, lastCheck: WatchCheck? = nil
  ) {
    self.stop = stop
    self.launchedAt = launchedAt
    self.pending = pending
    self.repeats = repeats
    self.conditionError = conditionError
    self.lastCheck = lastCheck
  }

  public mutating func inheritLaunches(from previous: EventTriggerState) {
    if stop == previous.stop { recentLaunches = previous.recentLaunches }
  }

  public mutating func clamp(to now: Date) {
    launchedAt = launchedAt.map { min($0, now) }
    recentLaunches = recentLaunches.map { min($0, now) }
    if let pending {
      self.pending?.firstAt = min(pending.firstAt, now)
      self.pending?.lastAt = min(pending.lastAt, now)
    }
    if let repeats { self.repeats?.since = min(repeats.since, now) }
    if let conditionError { self.conditionError?.at = min(conditionError.at, now) }
    lastCheck?.clamp(to: now)
  }
}

private enum Limit {
  static let launches = 100
  static let period: TimeInterval = 10 * 60
  static let repeats = 10
  static let repeatPeriod: TimeInterval = 60 * 60
}

extension EventTriggerState {
  public enum Reception: Equatable, Sendable {
    case pending
    case stopped
    case closed
    case notMatched
    case failed(reason: String)
    case missed
  }

  public mutating func receive(_ event: TriggerEvent, by rules: EventRules) -> Reception {
    guard stop == nil else { return .stopped }
    guard rules.hours.isOpen(at: event.at) else { return .closed }
    do {
      let isMatched = try rules.matches(event.payload)
      conditionError = nil
      guard isMatched else { return .notMatched }
    } catch {
      let previous = conditionError.flatMap { $0.reason == error.reason ? $0 : nil }
      conditionError = previous ?? ConditionError(at: event.at, reason: error.reason)
      return .failed(reason: error.reason)
    }
    if rules.skipsDuringRun, event.isDuringRun { return .missed }
    pending = PendingEvent(
      firstAt: pending?.firstAt ?? event.at, lastAt: event.at, payload: event.payload,
      mayBeOwnChange: pending?.mayBeOwnChange ?? event.mayBeOwnChange)
    return .pending
  }
}

extension EventTriggerState {
  public enum Launch: Equatable, Sendable {
    case launched(JSONValue)
    case missed(JSONValue)
    case stopped
    case neverOpens
  }

  public func nextLaunch(by rules: EventRules, now: Date) -> Date? {
    guard stop == nil, let due = due(by: rules) else { return nil }
    let ready = max(due.at, now)
    return rules.hours.nextOpening(from: ready) ?? ready
  }

  public mutating func launchPending(
    at now: Date, by rules: EventRules, isBlocked: Bool
  ) -> Launch? {
    guard stop == nil, let pending, let due = due(by: rules), due.at <= now else { return nil }
    let opening = rules.hours.nextOpening(from: now)
    if let opening, opening > now { return nil }
    self.pending = nil
    guard opening != nil else { return .neverOpens }
    guard !isBlocked else { return .missed(pending.payload) }
    recentLaunches = recentLaunches.filter { $0 > now - Limit.period }
    let isRepeat = pending.mayBeOwnChange && !due.waitsForCooldown
    if !isRepeat { repeats = nil }
    if let reason = reasonToStop(at: now) {
      stop = Stop(at: now, reason: reason)
      return .stopped
    }
    recentLaunches.append(now)
    if isRepeat {
      repeats = Repeats(count: (repeats?.count ?? 0) + 1, since: repeats?.since ?? now)
    }
    launchedAt = now
    return .launched(pending.payload)
  }

  private func due(by rules: EventRules) -> (at: Date, waitsForCooldown: Bool)? {
    guard let pending else { return nil }
    let quiet = min(pending.lastAt + rules.debounce, pending.firstAt + rules.debounce * 10)
    guard rules.cooldown > 0, let cooled = launchedAt.map({ $0 + rules.cooldown }), cooled > quiet
    else { return (quiet, false) }
    return (cooled, true)
  }

  private func reasonToStop(at now: Date) -> String? {
    if recentLaunches.count >= Limit.launches {
      return "started \(recentLaunches.count) times in \(Int(Limit.period / 60)) minutes"
    }
    guard let repeats,
      repeats.count >= Limit.launches
        || repeats.count >= Limit.repeats && now >= repeats.since + Limit.repeatPeriod
    else { return nil }
    return "started \(repeats.count) times in a row because of changes made during its own runs"
  }
}

extension EventTriggerState {
  public enum Problem: Equatable, Sendable {
    case stopped
    case check
    case condition(reason: String)
  }

  public struct DatedProblem: Equatable, Sendable {
    public let problem: Problem
    public let since: Date
  }

  public var problems: [Problem] { datedProblems.map(\.problem) }

  public var datedProblems: [DatedProblem] {
    [
      stop.map { DatedProblem(problem: .stopped, since: $0.at) },
      lastCheck?.problemSince.map { DatedProblem(problem: .check, since: $0) },
      conditionError.map {
        DatedProblem(problem: .condition(reason: $0.reason), since: $0.at)
      },
    ].compactMap(\.self)
  }
}
