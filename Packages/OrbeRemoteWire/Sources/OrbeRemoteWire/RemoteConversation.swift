import Foundation

public struct RemoteConversation: Codable, Equatable, Sendable {
  public let prompt: Prompt?
  public let response: Response?
  public let questions: [Question]?

  public init(prompt: Prompt?, response: Response?, questions: [Question]?) {
    self.prompt = prompt
    self.response = response
    self.questions = questions
  }

  public struct Prompt: Codable, Equatable, Sendable {
    public let text: String
    public let truncated: Bool

    public init(text: String, truncated: Bool) {
      self.text = text
      self.truncated = truncated
    }
  }

  public struct Response: Codable, Equatable, Sendable {
    public let text: String
    public let truncated: Bool
    public let answersPrompt: Bool

    public init(text: String, truncated: Bool, answersPrompt: Bool) {
      self.text = text
      self.truncated = truncated
      self.answersPrompt = answersPrompt
    }
  }

  public struct Question: Codable, Equatable, Sendable {
    public let question: String
    public let options: [String]
    public let multiSelect: Bool

    public init(question: String, options: [String], multiSelect: Bool) {
      self.question = question
      self.options = options
      self.multiSelect = multiSelect
    }
  }
}
