import Foundation

public struct PlannedRun: Equatable, Sendable {
  public enum Status: String, Sendable {
    case planned, held, skipped
    case started
  }

  public let scheduledAt: Date
  public private(set) var status: Status
  public private(set) var movedTo: Date?

  public init(scheduledAt: Date, status: Status = .planned, movedTo: Date? = nil) {
    self.scheduledAt = scheduledAt
    self.status = status
    self.movedTo = movedTo
  }

  public var startsAt: Date { movedTo ?? scheduledAt }

  public var isChanged: Bool { self != PlannedRun(scheduledAt: scheduledAt) }

  public mutating func hold(now: Date) throws(JobOperationError) {
    try require([.planned], now)
    status = .held
  }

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

  public mutating func start(now: Date) throws(JobOperationError) {
    try require([.planned, .held], now)
    status = .started
  }

  public mutating func skip(now: Date) throws(JobOperationError) {
    try require([.planned, .held], now)
    status = .skipped
  }

  private func require(_ accepted: [Status], _ now: Date) throws(JobOperationError) {
    guard accepted.contains(status) else {
      throw JobOperationError(reason: "the planned run is \(status.rawValue)")
    }
    guard status == .held || now < startsAt else {
      throw JobOperationError(reason: "the time of the planned run has passed")
    }
  }
}
