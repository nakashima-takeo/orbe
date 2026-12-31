import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct LinkTests {
  let now = Date()

  func makeState(_ change: (inout Mac) -> Void, isReadable: Bool = true) -> AppState {
    var data = SampleData(now: now)
    change(&data.macs[0])
    return AppState(macs: SampleMacs(data, isReadable: isReadable))
  }

  @Test("接続できない Mac の項目は一覧に出さず、開いている会話は、最後に受け取った中身と理由を出す")
  func unreachableMac() throws {
    let state = makeState { $0.link = .unreachable(.tailscaleOff, lastConnected: now) }
    #expect(state.agents.waiting.map(\.title) == ["依存パッケージの更新"])
    #expect(state.sections.isEmpty)
    let detail = try state.detail(.tab(SampleData.rateTab))
    #expect(
      detail.outage == Outage(mac: "MacBook Pro", obstacle: .tailscaleOff, lastConnected: now))
    #expect(detail.header.title == "レート制限の調査")
  }

  @Test("接続中は、最後に受け取った項目を出し続ける") func connectingMac() {
    let connected = makeState { _ in }
    #expect(makeState { $0.link = .connecting }.agents == connected.agents)
  }

  @Test("時計のずれた Mac の時刻は、iPhone の時刻に直して並べる") func clockOffset() throws {
    let state = makeState { $0.clockOffset = 600 }
    let row = try #require(state.agents.waiting.first { $0.title == "emit API の移行" })
    #expect(row.since == now.addingTimeInterval(-180 - 600))
  }

  @Test("中身を読み取れないときは、そのことを示し、回答のボタンは出さない") func unreadable() throws {
    let state = makeState({ _ in }, isReadable: false)
    let message = Detail.Content.message("内容を読み取れませんでした。")
    #expect(try state.detail(.tab(SampleData.emitTab)).body == .content(message, nil))
    #expect(
      try state.detail(.tab(SampleData.docsTab)).body
        == .content(message, .reply(SampleData.docsTab)))
  }

  @Test("ジョブが使用中のタブは、完了と実行中の一覧に出さない") func tabHeldByJob() {
    let state = makeState { mac in
      for index in mac.contents?.tabs.indices ?? 0..<0 {
        mac.contents?.tabs[index].isHeldByJob = true
      }
    }
    #expect(state.agents.done.map(\.title) == ["CI のエラー修正"])
    #expect(state.agents.working.map(\.title) == ["夜間テストの失敗"])
    #expect(state.agents.waiting.count == 3)
  }
}
