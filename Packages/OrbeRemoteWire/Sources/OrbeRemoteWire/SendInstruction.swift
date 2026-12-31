import Foundation

public struct SendInstructionRequest: Codable, Equatable, Sendable {
  public var tabId: Int
  public var text: String
  public var requestId: UUID

  public init(tabId: Int, text: String, requestId: UUID) {
    self.tabId = tabId
    self.text = text
    self.requestId = requestId
  }
}

public struct SendInstructionReply: Codable, Equatable, Sendable {
  public enum Outcome: String, Codable, Sendable {
    case sent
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
