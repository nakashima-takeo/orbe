import Foundation

/// 予定の 1 回。1 つのジョブの中では、きっかけの ID と元の予定日時の組で区別する。複数の予定のきっかけが、同じ日時に重なることがある
/// ため。きっかけの ID は、この型ではなく、保存する側のキーが持つ。
public struct PlannedRun: Equatable, Sendable {
  public enum Status: String, Sendable {
    case planned, held, skipped
    /// 操作で起動した。予定の時刻には起動しない。
    case started
  }

  public let scheduledAt: Date
  public private(set) var status: Status
  /// 変更した起動日時。nil なら、元の予定日時に起動する。
  public private(set) var movedTo: Date?

  public init(scheduledAt: Date, status: Status = .planned, movedTo: Date? = nil) {
    self.scheduledAt = scheduledAt
    self.status = status
    self.movedTo = movedTo
  }

  public var startsAt: Date { movedTo ?? scheduledAt }

  /// 計算で求めた予定から変わっているか。保存が要るのは、変わった回だけ。
  public var isChanged: Bool { self != PlannedRun(scheduledAt: scheduledAt) }

  public mutating func hold(now: Date) throws(JobOperationError) {
    try require([.planned], now)
    status = .held
  }

  /// 保留かスキップを取り消す。起動日時を過ぎた保留なら起動済みになり、true を返す。呼び出し側は、すぐに起動する。
  public mutating func release(now: Date) throws(JobOperationError) -> Bool {
    try require([.held, .skipped], now)
    status = startsAt <= now ? .started : .planned
    return status == .started
  }

  public mutating func reschedule(to date: Date, now: Date) throws(JobOperationError) {
    try require([.planned, .held], now)
    guard now < date else { throw JobOperationError(reason: "the new time must be in the future") }
    movedTo = date == scheduledAt ? nil : date
  }

  /// 先行起動。
  public mutating func start(now: Date) throws(JobOperationError) {
    try require([.planned, .held], now)
    status = .started
  }

  public mutating func skip(now: Date) throws(JobOperationError) {
    try require([.planned, .held], now)
    status = .skipped
  }

  /// 起動日時を過ぎても操作できるのは、保留中の回だけ。
  private func require(_ accepted: [Status], _ now: Date) throws(JobOperationError) {
    guard accepted.contains(status) else {
      throw JobOperationError(reason: "the planned run is \(status.rawValue)")
    }
    guard status == .held || now < startsAt else {
      throw JobOperationError(reason: "the time of the planned run has passed")
    }
  }
}
