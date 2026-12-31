import XCTest

@testable import Orbe

final class HarnessUserQuestionAnswerTests: OrbeTestCase {
  private func question(multiSelect: Bool) -> HarnessUserQuestion {
    HarnessUserQuestion(
      question: "色", header: "色",
      options: ["赤", "青", "緑"].map { .init(label: $0, description: "") },
      multiSelect: multiSelect)
  }

  func testASingleChoiceTakesEitherAnOptionOrAText() {
    let question = question(multiSelect: false)
    XCTAssertEqual(question.answerText(optionIndices: [1], freeText: nil), "青")
    XCTAssertEqual(question.answerText(optionIndices: [], freeText: " 白 \n"), "白")
    XCTAssertNil(question.answerText(optionIndices: [], freeText: " \n"))
    XCTAssertNil(question.answerText(optionIndices: [0, 1], freeText: nil))
    XCTAssertNil(question.answerText(optionIndices: [0], freeText: "白"))
  }

  func testMultipleChoicesAreJoinedInTheOrderShown() {
    let question = question(multiSelect: true)
    XCTAssertEqual(question.answerText(optionIndices: [2, 0], freeText: " 白 "), "赤, 緑, 白")
    XCTAssertEqual(question.answerText(optionIndices: [], freeText: "白"), "白")
    XCTAssertNil(question.answerText(optionIndices: [], freeText: nil))
  }
}
