import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct QuestionDraftTests {
  let state = AppState.sample()
  let request = SampleData.gatewayRequest
  let questions = SampleTexts.cleanupQuestions

  @Test("質問を途中で離れても、開き直すと、選んだ答えと書いた文字が残り、最初の問いから始まる") func draftSurvivesLeaving() {
    state.open(.detail(.request(request)))
    state[draft: request, questions].pick(.option("1"))
    state[draft: request, questions].move(to: 1)
    state[draft: request, questions].pick(.freeText)
    state[draft: request, questions].freeText = "夜だけ消す"
    let answers = state[draft: request, questions].answers
    state.path.removeLast()
    state.open(.detail(.tab(SampleData.gatewayTab)))
    #expect(state[draft: request, questions].index == 0)
    #expect(state[draft: request, questions].isPicked(.option("1")))
    #expect(state[draft: request, questions].answers == answers)
  }

  @Test("途中の答えは、送った後と、問い合わせが無くなった後には残らない", arguments: [true, false])
  func draftEndsWithRequest(isSent: Bool) async {
    state.open(.detail(.request(request)))
    state[draft: request, questions].move(to: 1)
    state[draft: request, questions].pick(.option("1"))
    if isSent {
      await state.submit(questions, to: request)
    } else {
      state.path.removeLast()
      await state.unregister(request.mac)
    }
    state.open(.settings())
    #expect(state[draft: request, questions] == QuestionDraft(questions))
  }

  @Test("書いた指示・修正の文は、画面を離れても残り、宛先の Mac の登録を解除すると残らない", arguments: [false, true])
  func textSurvivesLeaving(isUnregistered: Bool) async {
    let state = AppState.sample(including: .plan)
    let mac = SampleData.macMini
    let revised = RequestRef(mac: mac, id: "reconnect")
    let workspace = WorkspaceRef(mac: mac, id: SampleData.core.id)
    let written = ["間隔は 5 秒から", "もう一度", "直して"]
    state.open(.newConversation(workspace))
    state[revision: revised] = written[0]
    state[instruction: SampleData.ciTab].text = written[1]
    state[opening: .new(in: workspace)].text = written[2]
    state.path = []
    if isUnregistered { await state.unregister(mac) }
    state.open(.settings())
    let texts = [
      state[revision: revised], state[instruction: SampleData.ciTab].text,
      state[opening: .new(in: workspace)].text,
    ]
    #expect(texts == (isUnregistered ? ["", "", ""] : written))
  }
}
