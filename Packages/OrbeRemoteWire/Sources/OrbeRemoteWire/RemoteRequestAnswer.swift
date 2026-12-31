import Foundation

public struct RemoteRequestAnswer: Codable, Equatable, Sendable {
  public let requestId: String
  public let optionId: String?
  public let text: String?
  public let answers: [Answer]?

  public init(requestId: String, optionId: String, text: String? = nil) {
    self.requestId = requestId
    self.optionId = optionId
    self.text = text
    answers = nil
  }

  public init(requestId: String, answers: [Answer]) {
    self.requestId = requestId
    optionId = nil
    text = nil
    self.answers = answers
  }

  public struct Answer: Codable, Equatable, Sendable {
    public let questionId: String
    public let optionIds: [String]
    public let text: String?

    public init(questionId: String, optionIds: [String], text: String? = nil) {
      self.questionId = questionId
      self.optionIds = optionIds
      self.text = text
    }
  }
}

public struct RemoteAnswerOutcome: Codable, Equatable, Sendable {
  public let outcome: String
  public let reason: String?

  public static let accepted = Self(outcome: "accepted", reason: nil)
  public static let alreadyAnswered = Self(outcome: "already_answered", reason: nil)

  public static func notDelivered(_ reason: UndeliveredReason) -> Self {
    Self(outcome: "not_delivered", reason: reason.rawValue)
  }

  public enum UndeliveredReason: String, Sendable {
    case closed
    case agentEnded = "agent_ended"
    case macOnly = "mac_only"
    case notFound = "not_found"
  }
}
