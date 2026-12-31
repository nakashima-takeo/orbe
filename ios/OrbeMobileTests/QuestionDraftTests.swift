import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct QuestionDraftTests {
  let state = AppState(macs: SampleMacs(SampleData(now: Date())))
  let request = SampleData.gatewayRequest
  let questions = SampleTexts.cleanupQuestions

  @Test("質問を途中で離れても、開き直すと、選んだ答えと書いた文字が残り、最初の問いから始まる") func draftSurvivesLeaving() {
    state.open(.detail(.request(request)))
    state[draft: request, questions].pick = .option("1")
    state[draft: request, questions].move(to: 1)
    state[draft: request, questions].pick = .freeText
    state[draft: request, questions].freeText = "夜だけ消す"
    let answers = state[draft: request, questions].answers
    state.path.removeLast()
    state.open(.detail(.tab(SampleData.gatewayTab)))
    #expect(state[draft: request, questions].index == 0)
    #expect(state[draft: request, questions].pick == .option("1"))
    #expect(state[draft: request, questions].answers == answers)
  }

  @Test("途中の答えは、送った後と、問い合わせが無くなった後には残らない", arguments: [true, false])
  func draftEndsWithRequest(isSent: Bool) {
    state.open(.detail(.request(request)))
    state[draft: request, questions].move(to: 1)
    state[draft: request, questions].pick = .option("1")
    if isSent {
      state.submit(&state[draft: request, questions], to: request)
    } else {
      state.path.removeLast()
      state.unregister(request.mac)
    }
    state.open(.settings())
    #expect(state[draft: request, questions] == QuestionDraft(questions))
  }
}
