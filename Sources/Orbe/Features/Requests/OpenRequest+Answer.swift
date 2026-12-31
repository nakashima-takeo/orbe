import Foundation
import OrbeRemoteWire

extension OpenRequest {
  enum Decision {
    case answer(HarnessInquiryAnswer)
    case interrupt
  }

  static func decision(
    for answer: RemoteRequestAnswer, to inquiry: HarnessInquiry, among choices: [Choice]
  ) throws(ControlError) -> Decision {
    switch (answer.optionId, answer.answers) {
    case (let optionId?, nil):
      guard let choice = choices.first(where: { $0.id == optionId }) else {
        throw invalid("optionId")
      }
      return switch choice {
      case .cli(let option): .answer(.permission(optionId: option.optionId))
      case .interrupt: .interrupt
      }
    case (nil, let answers?):
      guard case .question(let questions) = inquiry.kind else { throw invalid("answers") }
      return .answer(.question(answers: try texts(of: answers, to: questions)))
    default:
      throw ControlError(code: -32602, message: "pass either optionId or answers")
    }
  }

  private static func texts(
    of answers: [RemoteRequestAnswer.Answer], to questions: [HarnessUserQuestion]
  ) throws(ControlError) -> [String] {
    guard answers.count == questions.count else { throw invalid("answers") }
    var texts: [String] = []
    for (index, question) in questions.enumerated() {
      guard let answer = answers.first(where: { $0.questionId == String(index) }),
        let text = question.answerText(answer)
      else { throw invalid("answers") }
      texts.append(text)
    }
    return texts
  }

  private static func invalid(_ key: String) -> ControlError {
    ControlError(code: -32602, message: "invalid \(key)")
  }
}

extension HarnessUserQuestion {
  fileprivate func answerText(_ answer: RemoteRequestAnswer.Answer) -> String? {
    if let text = answer.text, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return nil
    }
    let ids = options.indices.map(String.init)
    let chosen = answer.optionIds.compactMap(ids.firstIndex(of:))
    guard chosen.count == answer.optionIds.count, Set(chosen).count == chosen.count else {
      return nil
    }
    return answerText(optionIndices: Set(chosen), freeText: answer.text)
  }
}
