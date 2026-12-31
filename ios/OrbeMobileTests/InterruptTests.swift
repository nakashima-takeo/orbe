import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct InterruptTests {
  @Test("中断すると、タブはアイドルになり、同じタブのほかの問い合わせも消える") func endsTurn() {
    let state = AppState(macs: SampleMacs(SampleData(now: Date(), including: .secondRequest)))
    let working = state.agents.working
    #expect(
      state.choose(
        SampleTexts.interrupt, for: SampleData.adapterRequest, .permission(SampleTexts.adapter)))
    #expect(state.agents.waiting.map(\.title) == ["deploy スクリプトの整理", "依存パッケージの更新"])
    #expect(state.agents.working == working)
    #expect(
      Detail(.tab(SampleData.emitTab), in: state.macs)?.body
        == .content(
          .conversation(Conversation(prompt: "emit API を新しいテーブルに移行して")),
          .reply(SampleData.emitTab)))
  }

  @Test(
    "中断すると、開いている画面がその会話に替わり、戻ると、開いた元の一覧に戻る",
    arguments: [
      (.agents, .request(SampleData.gatewayRequest)),
      (.workspaces, .tab(SampleData.gatewayTab)),
    ] as [(RootTab, Subject)])
  func staysInConversation(root: RootTab, subject: Subject) {
    let state = AppState(macs: SampleMacs(SampleData(now: Date())))
    let questions = RequestContent.questions(
      SampleTexts.cleanupQuestions, choices: [SampleTexts.interrupt])
    let conversation = Route.detail(.tab(SampleData.gatewayTab))
    state.show(root)
    state.open(.detail(subject))
    #expect(state.choose(SampleTexts.interrupt, for: SampleData.gatewayRequest, questions))
    #expect(state.path == [conversation])
    #expect(state.notice(on: conversation) == "中断しました")
    #expect(state.notice(on: nil) == nil)
    state.path = []
    #expect(state.root == root)
    #expect(state.notice == nil)
  }
}
