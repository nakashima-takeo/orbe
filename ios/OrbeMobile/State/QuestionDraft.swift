import Foundation

struct QuestionDraft: Hashable {
  enum Pick: Hashable {
    case option(Question.Option.ID)
    case freeText
  }

  let questions: [Question]
  private(set) var index = 0
  var hasFailed = false
  private var picks: [Question.ID: Pick] = [:]
  private var texts: [Question.ID: String] = [:]

  init(_ questions: [Question]) {
    self.questions = questions
    pickFirstIfUnseen()
  }

  var current: Question { questions[index] }
  var isLast: Bool { index == questions.count - 1 }

  var pick: Pick? {
    get { picks[current.id] }
    set { picks[current.id] = newValue }
  }

  var freeText: String {
    get { texts[current.id] ?? "" }
    set { texts[current.id] = newValue }
  }

  var answers: [QuestionAnswer]? {
    let answers = questions.compactMap(answer)
    return answers.count == questions.count ? answers : nil
  }

  var canAdvance: Bool { answer(to: current) != nil }

  var next: Int? { isLast ? questions.firstIndex { answer(to: $0) == nil } : index + 1 }

  func isAnswered(at index: Int) -> Bool {
    index != self.index && answer(to: questions[index]) != nil
  }

  mutating func move(to index: Int) {
    self.index = index
    hasFailed = false
    pickFirstIfUnseen()
  }

  private mutating func pickFirstIfUnseen() {
    guard picks[current.id] == nil else { return }
    picks[current.id] =
      current.options.first.map { .option($0.id) } ?? (current.allowsFreeText ? .freeText : nil)
  }

  private func answer(to question: Question) -> QuestionAnswer? {
    switch picks[question.id] {
    case .option(let id): return QuestionAnswer(question: question.id, value: .option(id))
    case .freeText:
      let text = (texts[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      return text.isEmpty ? nil : QuestionAnswer(question: question.id, value: .text(text))
    case nil: return nil
    }
  }
}
