import Foundation

struct RemoteConversation: Codable, Equatable, Sendable {
  let prompt: Prompt?
  let response: Response?
  let questions: [Question]?

  struct Prompt: Codable, Equatable, Sendable {
    let text: String
    let truncated: Bool
  }

  struct Response: Codable, Equatable, Sendable {
    let text: String
    let truncated: Bool
    let answersPrompt: Bool
  }

  struct Question: Codable, Equatable, Sendable {
    let question: String
    let options: [String]
    let multiSelect: Bool
  }
}
