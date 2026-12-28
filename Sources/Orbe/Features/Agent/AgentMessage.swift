import Foundation

struct AgentMessage: Codable, Equatable {
  let text: String
  let source: String?

  init(text: String, source: String? = nil) {
    self.text = text
    self.source = source
  }
}
