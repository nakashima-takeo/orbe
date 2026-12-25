import Foundation

public enum JobRunStatus: String, Sendable {
  case planned
  case held
  case queued
  case running, waitingInput
  case succeeded, failed, skipped, cancelled
}

public struct JobOperationError: Error, Equatable, Sendable {
  public let reason: String

  public init(reason: String) { self.reason = reason }
}

public struct StepAddress: Hashable, Sendable {
  public let run: UUID
  public let step: String

  public init(run: UUID, step: String) {
    self.run = run
    self.step = step
  }
}
