import Foundation

public struct RemoteConversation: Codable, Equatable, Sendable {
  public let prompt: Prompt?
  public let response: Response?

  public init(prompt: Prompt?, response: Response?) {
    self.prompt = prompt
    self.response = response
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
}
