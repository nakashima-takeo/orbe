import Foundation
import OrbeRemoteWire

extension OpenRequest {
  enum Decision {
    case choice(Choice, text: String?)
    case answers([String])
  }

  func decision(for answer: RemoteRequestAnswer) throws(ControlError) -> Decision {
    switch (answer.optionId, answer.answers) {
    case (let optionId?, nil):
      guard let choice = choices.first(where: { $0.id == optionId }) else {
        throw Self.invalid("optionId")
      }
      guard choice.accepts(text: answer.text) else { throw Self.invalid("text") }
      return .choice(choice, text: answer.text)
    case (nil, let answers?):
      guard let questions else { throw Self.invalid("answers") }
      guard answer.text == nil else { throw Self.invalid("text") }
      return .answers(try Self.texts(of: answers, to: questions))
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

extension OpenRequest.Choice {
  var requiresText: Bool {
    if case .claude(.revise) = self { true } else { false }
  }

  fileprivate func accepts(text: String?) -> Bool {
    guard requiresText else { return text == nil }
    return text?.isAcceptable == true
  }
}

extension String {
  fileprivate var isAcceptable: Bool {
    utf8.count <= ControlParams.maxPromptBytes
      && !trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}

extension HarnessUserQuestion {
  fileprivate func answerText(_ answer: RemoteRequestAnswer.Answer) -> String? {
    guard answer.text?.isAcceptable != false else { return nil }
    let ids = options.indices.map(String.init)
    let chosen = answer.optionIds.compactMap(ids.firstIndex(of:))
    guard chosen.count == answer.optionIds.count, Set(chosen).count == chosen.count else {
      return nil
    }
    return answerText(optionIndices: Set(chosen), freeText: answer.text)
  }
}
