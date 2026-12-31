import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct InterruptTests {
  @Test("中断すると、タブはアイドルになり、同じタブのほかの問い合わせも消える") func endsTurn() async throws {
    let state = AppState.sample(including: .secondRequest)
    let working = state.agents.working
    await state.choose(SampleTexts.interrupt, for: SampleData.adapterRequest)
    #expect(state.agents.waiting.map(\.title) == ["deploy スクリプトの整理", "依存パッケージの更新"])
    #expect(state.agents.working == working)
    #expect(
      try state.detail(.tab(SampleData.emitTab)).body
        == .content(
          .conversation(Conversation("emit API を新しいテーブルに移行して")),
          .reply(SampleData.emitTab)))
  }

  @Test(
    "中断すると、開いている画面がその会話に替わり、戻ると、開いた元の一覧に戻る",
    arguments: [
      (.agents, .request(SampleData.gatewayRequest)),
      (.workspaces, .tab(SampleData.gatewayTab)),
    ] as [(RootTab, Subject)])
  func staysInConversation(root: RootTab, subject: Subject) async {
    let state = AppState.sample()
    let conversation = Route.detail(.tab(SampleData.gatewayTab))
    state.show(root)
    state.open(.detail(subject))
    await state.choose(SampleTexts.interrupt, for: SampleData.gatewayRequest)
    #expect(state.path == [conversation])
    #expect(state.notice(on: conversation) == Notice(text: "回答を送信しました"))
    #expect(state.notice(on: nil) == nil)
    state.path = []
    #expect(state.root == root)
    #expect(state.notice == nil)
  }
}
