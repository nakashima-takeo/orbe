import Foundation

extension HarnessHandoffContext {
  static let questionBytes = 3_072
  static let questionLines = 60
  static let openQuestionsGuidance =
    "利用者への質問の回答は、質問番号を付けたメッセージで届きます。同じ質問を繰り返す必要はありません。"

  struct OpenQuestion {
    let id: String
    let questions: [HarnessUserQuestion]
    let isAnswered: Bool
  }

  static func collectOpenQuestions(_ source: Source) -> [OpenQuestion] {
    let target = source.target
    let deliveries = target.inbox + source.redeliveries
    return target.entries.compactMap { entry in
      guard case .askUserAccepted(let id, let questions) = entry else { return nil }
      let wait = HarnessWait.user(id)
      let isAnswered = deliveries.contains {
        HarnessMessages.isAnswer($0.kind, summary: $0.summary, to: wait)
      }
      guard isAnswered || target.waits.contains(wait) else { return nil }
      return OpenQuestion(id: id, questions: questions, isAnswered: isAnswered)
    }
  }

  static func renderOpenQuestions(_ open: [OpenQuestion], budget: Int) -> String {
    let lines = open.map { item in
      let content = bounded(
        item.questions.map(questionText).joined(separator: "\n"), maxBytes: questionBytes,
        maxLines: questionLines)
      return "- 質問 \(item.id)（\(item.isAnswered ? "回答済み" : "未回答")）\n  "
        + content.replacingLiteral("\n", with: "\n  ")
    }
    return renderList(
      heading: "## 利用者への質問", lines: lines, total: open.count, budget: budget)
  }

  private static func questionText(_ question: HarnessUserQuestion) -> String {
    let title =
      question.header.isEmpty ? question.question : "\(question.header): \(question.question)"
    let options = question.options.map { option in
      option.description.isEmpty ? "- \(option.label)" : "- \(option.label): \(option.description)"
    }
    return ([title] + options).joined(separator: "\n")
  }
}
