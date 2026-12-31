import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct DetailTests {
  struct MacOnlyWait {
    let title: String
    var tab: TabRef?
    let content: Detail.Content
  }

  @Test(
    "Mac でだけ答えられる待ちには、待っている内容と、その Mac で回答する案内を出す",
    arguments: [
      MacOnlyWait(
        title: "セル描画の修正", tab: SampleData.cellTab, content: .screen(SampleTexts.cellScreen)),
      MacOnlyWait(
        title: "ビルドの警告の解消", tab: SampleData.buildTab,
        content: .conversation(
          Conversation(prompt: "ビルドの警告をなくして", response: SampleTexts.buildResponse),
          heading: "npm install --save-dev remark-lint")),
      MacOnlyWait(title: "リンク切れの確認", content: .permission(SampleTexts.linkCheck)),
    ])
  func requestAnswerableOnlyOnMac(wait: MacOnlyWait) throws {
    let macs = SampleMacs(SampleData(now: Date(), including: .macOnlyRequest))
    let row = try #require(AgentList(macs.all).waiting.first { $0.title == wait.title })
    let guide = "MacBook Pro で回答してください"
    #expect(row.message == guide)
    for subject in [row.subject] + (wait.tab.map { [.tab($0)] } ?? []) {
      #expect(Detail(subject, in: macs)?.body == .content(wait.content, .answerOnMac(guide)))
    }
  }
}
