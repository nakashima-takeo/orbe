import Foundation

/// 起動を待っているできごと。後から来たできごとは、ここへまとまる。
public struct PendingEvent: Equatable, Sendable {
  public internal(set) var firstAt: Date
  public internal(set) var lastAt: Date
  /// 最後のできごとのもの。
  public let payload: JSONValue
  /// 最初のできごとが、ジョブ自身による変化かもしれない。
  public let mayBeOwnChange: Bool

  public init(firstAt: Date, lastAt: Date, payload: JSONValue, mayBeOwnChange: Bool) {
    self.firstAt = firstAt
    self.lastAt = lastAt
    self.payload = payload
    self.mayBeOwnChange = mayBeOwnChange
  }
}

/// できごとで起動するきっかけ 1 つの、間引きと停止の状態。
public struct EventTriggerState: Equatable, Sendable {
  /// 起動を繰り返しすぎたので止めた。
  public struct Stop: Equatable, Sendable {
    public let at: Date
    public let reason: String

    public init(at: Date, reason: String) {
      self.at = at
      self.reason = reason
    }
  }

  /// ジョブ自身によるものかもしれない変化での起動が、途切れずに続いている分。
  public struct Repeats: Equatable, Sendable {
    public let count: Int
    /// 最初の起動の時刻。
    public internal(set) var since: Date

    public init(count: Int, since: Date) {
      self.count = count
      self.since = since
    }
  }

  public private(set) var stop: Stop?
  /// 最後に起動した時刻。見送りは含まない。
  public private(set) var launchedAt: Date?
  public private(set) var pending: PendingEvent?
  public private(set) var repeats: Repeats?
  /// 最後のできごとで `when` の計算が誤りになったときの理由。
  public private(set) var conditionError: String?
  public internal(set) var lastCheck: WatchCheck?

  /// 直近の `Limit.period` の間に起動した時刻。保存しない。
  private var recentLaunches: [Date] = []

  public init(
    stop: Stop? = nil, launchedAt: Date? = nil, pending: PendingEvent? = nil,
    repeats: Repeats? = nil, conditionError: String? = nil, lastCheck: WatchCheck? = nil
  ) {
    self.stop = stop
    self.launchedAt = launchedAt
    self.pending = pending
    self.repeats = repeats
    self.conditionError = conditionError
    self.lastCheck = lastCheck
  }

  /// 保存しない起動の時刻を、`previous` から引き継ぐ。始め直していれば、0 から数える。
  public mutating func inheritLaunches(from previous: EventTriggerState) {
    if stop == previous.stop { recentLaunches = previous.recentLaunches }
  }

  /// 時計が戻ると、先の時刻になった記録のために、長く待ち続けることがあるので、今の時刻に直す。
  public mutating func clamp(to now: Date) {
    launchedAt = launchedAt.map { min($0, now) }
    recentLaunches = recentLaunches.map { min($0, now) }
    if let pending {
      self.pending?.firstAt = min(pending.firstAt, now)
      self.pending?.lastAt = min(pending.lastAt, now)
    }
    if let repeats { self.repeats?.since = min(repeats.since, now) }
    if let lastCheck { self.lastCheck?.at = min(lastCheck.at, now) }
  }
}

/// 停止の基準。
private enum Limit {
  /// どのきっかけも、`period` の間にこの数だけ起動したら止める。続けて起動した数の上限にも使う。
  static let launches = 100
  static let period: TimeInterval = 10 * 60
  /// ジョブ自身によるものかもしれない変化での起動が続き、この数と時間の両方に達したら止める。続けて届いた変化を 1 つずつ片付ける
  /// 使い方を、数だけでは見分けられないため。
  static let repeats = 10
  static let repeatPeriod: TimeInterval = 60 * 60
}

extension EventTriggerState {
  /// できごとを受け付けた結果。
  public enum Reception: Equatable, Sendable {
    /// 待ちに加えた。
    case pending
    case stopped
    /// 時間帯の外か、休業日。
    case closed
    case notMatched
    /// `when` の誤り。
    case failed(reason: String)
    /// 前の実行の間に起きたので見送った。
    case missed
  }

  public mutating func receive(_ event: TriggerEvent, by rules: EventRules) -> Reception {
    guard stop == nil else { return .stopped }
    guard rules.hours.isOpen(at: event.at) else { return .closed }
    // まとめた後に確かめると、条件に合ったできごとが、後から来た合わないものに置き換わる。
    do {
      let isMatched = try rules.matches(event.payload)
      conditionError = nil
      guard isMatched else { return .notMatched }
    } catch {
      conditionError = error.reason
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
  /// 待っているできごとで、起動しようとした結果。
  public enum Launch: Equatable, Sendable {
    case launched(JSONValue)
    /// 前の実行が終わっていない。
    case missed(JSONValue)
    /// 繰り返しすぎたので止めた。
    case stopped
    /// 時間帯と営業日が、この先は来ない。
    case neverOpens
  }

  /// 待っているできごとで起動する時刻。
  public func nextLaunch(by rules: EventRules, now: Date) -> Date? {
    guard stop == nil, let due = due(by: rules) else { return nil }
    let ready = max(due.at, now)
    return rules.hours.nextOpening(from: ready) ?? ready
  }

  /// 起動する時刻が来ていれば、待っているできごとを取り出す。来ていなければ nil。
  /// `isBlocked` は、前の実行が終わっていないので起動できないか。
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
    // `cooldownSeconds` の明けを待った起動は、利用者が決めた頻度で続いている。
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
    // できごとが途切れなくても起動するように、最初のできごとから数えた上限を置く。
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
  /// 放っておくと、できごとが起きてもジョブが起動しない問題。
  public enum Problem: Equatable, Sendable {
    /// 起動を繰り返しすぎたので止めた。
    case stopped
    /// 監視コマンドの失敗が続き、起動の条件に合うかを確かめられない。
    case check
    /// `when` の計算が誤りになる。
    case condition(reason: String)
  }

  /// 監視コマンドの失敗が何回続いたら問題とみなすか。通信の途切れなどの、すぐに直る失敗を除くため。
  private static let lastingFailures = 3

  public var problems: [Problem] {
    var problems: [Problem] = []
    if stop != nil { problems.append(.stopped) }
    if let lastCheck, lastCheck.failures >= Self.lastingFailures { problems.append(.check) }
    if let conditionError { problems.append(.condition(reason: conditionError)) }
    return problems
  }
}
