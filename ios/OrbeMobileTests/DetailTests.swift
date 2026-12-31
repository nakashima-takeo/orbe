import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct DetailTests {
  struct MacOnlyWait {
    let extra: SampleData.Extra
    let title: String
    var tab: TabRef?
    let content: Detail.Content
  }

  @Test(
    "Mac でだけ答えられる待ちには、待っている内容と、その Mac で回答する案内を出す",
    arguments: [
      MacOnlyWait(
        extra: .macOnlyRequest(screen: SampleTexts.cellScreen), title: "セル描画の修正",
        tab: SampleData.cellTab,
        content: .screen(SampleTexts.cellScreen)),
      MacOnlyWait(
        extra: .macOnlyWithoutScreen, title: "ビルドの警告の解消", tab: SampleData.buildTab,
        content: .conversation(
          Conversation(prompt: "ビルドの警告をなくして"),
          heading: "npm install --save-dev remark-lint")),
      MacOnlyWait(
        extra: .macOnlyWithoutScreen, title: "リンク切れの確認",
        content: .permission(SampleTexts.linkCheck)),
    ])
  func requestAnswerableOnlyOnMac(wait: MacOnlyWait) throws {
    let macs = SampleMacs(SampleData(now: Date(), including: wait.extra))
    let row = try #require(AgentList(macs.all).waiting.first { $0.title == wait.title })
    let guide = "MacBook Pro で回答してください"
    #expect(row.message == guide)
    for subject in [row.subject] + (wait.tab.map { [.tab($0)] } ?? []) {
      #expect(Detail(subject, in: macs)?.body == .content(wait.content, .answerOnMac(guide)))
    }
  }

  @Test("Mac でだけ答えられる待ちが先に出ていても、タブからは、アプリから答えられる問い合わせを開く")
  func tabPrefersAnswerableRequest() {
    let macs = SampleMacs(SampleData(now: Date(), including: .macOnlyWithoutScreen))
    #expect(
      Detail(.tab(SampleData.emitTab), in: macs)?.body
        == .request(SampleData.emitRequest, .permission(SampleTexts.migration)))
  }

  @Test(
    "完了とアイドルのタブには、会話か端末の文字と、続けて指示を送る欄を出し、シェルには欄を出さない",
    arguments: [
      (
        SampleData.docsTab,
        .content(
          .conversation(
            Conversation(
              prompt: "emit API の説明を README と docs に追記して", response: SampleTexts.docsResponse)),
          .reply(SampleData.docsTab))
      ),
      (
        SampleData.rateTab,
        .content(
          .conversation(
            Conversation(prompt: "429 が急に増えた原因を調べて", response: SampleTexts.rateResponse)),
          .reply(SampleData.rateTab))
      ),
      (SampleData.ciTab, .content(.screen(SampleTexts.ciScreen), .reply(SampleData.ciTab))),
      (SampleData.serverTab, .content(.screen(SampleTexts.serverScreen), nil)),
    ] as [(TabRef, Detail.Body)])
  func tabWithoutRequest(tab: TabRef, body: Detail.Body) {
    #expect(Detail(.tab(tab), in: SampleMacs(SampleData(now: Date())))?.body == body)
  }

  @Test(
    "開いた画面の見出しには、タブの状態を出し、シェルには出さない",
    arguments: [
      (SampleData.emitTab, .waiting), (SampleData.ciTab, .done(message: nil)),
      (SampleData.nightTab, .working), (SampleData.rateTab, .idle), (SampleData.serverTab, nil),
    ] as [(TabRef, Mac.AgentState?)])
  func headerShowsState(tab: TabRef, state: Mac.AgentState?) throws {
    let detail = try #require(Detail(.tab(tab), in: SampleMacs(SampleData(now: Date()))))
    #expect(detail.header.state == state)
  }

  @Test("実行中の会話には、直前の指示だけを出し、前の応答を出さない") func workingConversationHidesResponse() {
    #expect(
      Detail(.tab(SampleData.nightTab), in: SampleMacs(SampleData(now: Date())))?.body
        == .content(.conversation(Conversation(prompt: "昨夜のテストが失敗した原因を調べて")), .working))
  }
}
