import Foundation
import OrbeTerminalWire

struct AgentMessage: Equatable {
  let text: String
  let source: String?
  let questions: [AgentHookReport.Question]

  init(text: String, source: String? = nil, questions: [AgentHookReport.Question] = []) {
    self.text = text
    self.source = source
    self.questions = questions
  }
}
