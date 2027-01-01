import Foundation

struct QuestionDraft: Hashable {
  enum Pick: Hashable {
    case option(Question.Option.ID)
    case freeText
  }

  let questions: [Question]
  private(set) var index = 0
  private var picks: [Question.ID: Set<Pick>] = [:]
  private var texts: [Question.ID: String] = [:]

  init(_ questions: [Question]) {
    self.questions = questions
    pickFirstIfUnseen()
  }

  var current: Question { questions[index] }
  var isLast: Bool { index == questions.count - 1 }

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

  func isPicked(_ pick: Pick) -> Bool { picks[current.id]?.contains(pick) == true }

  func isAnswered(at index: Int) -> Bool {
    index != self.index && answer(to: questions[index]) != nil
  }

  mutating func pick(_ pick: Pick) {
    if current.allowsMultiple {
      picks[current.id, default: []].formSymmetricDifference([pick])
    } else {
      picks[current.id] = [pick]
    }
  }

  mutating func move(to index: Int) {
    self.index = index
    pickFirstIfUnseen()
  }

  private mutating func pickFirstIfUnseen() {
    guard !current.allowsMultiple, picks[current.id] == nil,
      let first = current.options.first.map({ Pick.option($0.id) })
        ?? (current.allowsFreeText ? .freeText : nil)
    else { return }
    picks[current.id] = [first]
  }

  private func answer(to question: Question) -> QuestionAnswer? {
    guard let picks = picks[question.id], !picks.isEmpty else { return nil }
    var answer = QuestionAnswer(
      question: question.id,
      options: question.options.map(\.id).filter { picks.contains(.option($0)) })
    if picks.contains(.freeText) {
      let text = (texts[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return nil }
      answer.text = text
    }
    return answer
  }
}
