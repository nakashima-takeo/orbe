import Foundation

public struct SendInstructionRequest: Codable, Equatable, Sendable {
  public var tabId: Int
  public var text: String
  public var requestId: UUID
  // 実行中なら、ターンが終わるまで預かる。
  public var queue: Bool?

  public init(tabId: Int, text: String, requestId: UUID, queue: Bool? = nil) {
    self.tabId = tabId
    self.text = text
    self.requestId = requestId
    self.queue = queue
  }
}

public struct SendInstructionReply: Codable, Equatable, Sendable {
  public enum Outcome: String, Codable, Sendable {
    case sent
    case queued
    case notStarted = "not_started"
    case failed
    case unknown
  }

  public var outcome: Outcome
  public var message: String?

  public init(outcome: Outcome, message: String? = nil) {
    self.outcome = outcome
    self.message = message
  }
}

public struct CancelInstructionRequest: Codable, Equatable, Sendable {
  public var tabId: Int
  // 予約したときの requestId。Mac で入れた予約は、一覧の ID。
  public var instructionId: UUID
  public var requestId: UUID

  public init(tabId: Int, instructionId: UUID, requestId: UUID) {
    self.tabId = tabId
    self.instructionId = instructionId
    self.requestId = requestId
  }
}

public struct CancelInstructionReply: Codable, Equatable, Sendable {
  public enum Outcome: String, Codable, Sendable {
    case cancelled
    case notFound = "not_found"
    case unknown
  }

  public var outcome: Outcome

  public init(outcome: Outcome) { self.outcome = outcome }
}

public struct MarkReadRequest: Codable, Equatable, Sendable {
  public var tabId: Int
  public var stateChangedAt: RemoteTimestamp

  public init(tabId: Int, stateChangedAt: RemoteTimestamp) {
    self.tabId = tabId
    self.stateChangedAt = stateChangedAt
  }
}

public struct MarkReadReply: Codable, Equatable, Sendable {
  public enum Outcome: String, Codable, Sendable {
    case read
    case superseded
  }

  public var outcome: Outcome

  public init(outcome: Outcome) { self.outcome = outcome }
}
