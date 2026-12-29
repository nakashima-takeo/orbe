import Foundation

@MainActor
@Observable
final class HarnessInquiryDraft {
  struct QuestionItem: Equatable {
    var selectedOptionIndex: Int?
    var checkedIndices: Set<Int> = []
    var cursorIndex: Int?
    var otherText = ""
    var hasVisited = false
  }

  struct Question: Equatable {
    var currentQuestionIndex = 0
    var items: [QuestionItem]

    init(count: Int) { items = Array(repeating: QuestionItem(), count: count) }
  }

  struct Permission: Equatable {
    var selectedButtonIndex: Int?
    var isRawInputExpanded = false
  }

  var question: Question
  var permission = Permission()

  init(_ kind: HarnessInquiryKind) {
    let count = if case .question(let questions) = kind { questions.count } else { 0 }
    question = Question(count: count)
  }
}

extension HarnessInquiryDraft: Equatable {
  nonisolated static func == (lhs: HarnessInquiryDraft, rhs: HarnessInquiryDraft) -> Bool {
    lhs === rhs
  }
}
