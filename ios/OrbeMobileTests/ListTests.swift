import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct ListTests {
  let now = Date()

  func makeState(including extra: SampleData.Extra? = nil) -> AppState {
    .sample(including: extra, now: now)
  }

  @Test("ホームには、待ち・完了・実行中が、すべての Mac の分を合わせて時刻の順に並ぶ") func listsWaitingDoneAndWorking() {
    let state = makeState()
    let agents = state.agents
    #expect(agents.waiting.map(\.title) == ["deploy スクリプトの整理", "emit API の移行", "依存パッケージの更新"])
    #expect(agents.waiting.map(\.isJob) == [false, false, true])
    #expect(agents.done.map(\.title) == ["ドキュメント更新", "CI のエラー修正"])
    #expect(agents.working.map(\.title) == ["renderer のテスト追加", "用語の統一", "夜間テストの失敗"])
    #expect(agents.waiting.map(\.mac) == ["MacBook Pro", "MacBook Pro", "Mac mini"])
    #expect(AgentList(state.macs.all.reversed()) == agents)
  }

  @Test("ホームの行を開くと、その行の項目が、同じ状態の印とともに出る") func opensTheSameItemAsRow() throws {
    let state = makeState(including: .plan)
    let agents = state.agents
    let rows: [(AgentList.Row, Mac.AgentState)] =
      agents.waiting.map { ($0, .waiting) }
      + agents.done.map { ($0, .done(message: $0.message)) }
      + agents.working.map { ($0, .working) }
    for (row, status) in rows {
      let header = try state.detail(row.subject).header
      #expect(
        header
          == Detail.Header(
            workspace: row.workspace, title: row.title, agent: row.agent, mac: row.mac,
            state: status))
    }
  }

  @Test("1 つのタブで 2 件待っているとき、行からはその問い合わせが、タブからは古いほうが開く")
  func rowOpensItsOwnRequest() throws {
    let state = makeState(including: .secondRequest)
    let rows = state.agents.waiting.filter { $0.title == "emit API の移行" }
    let opened = try rows.map { try state.request(of: $0.subject).0 }
    #expect(opened == [SampleData.emitRequest, SampleData.adapterRequest])
    let (oldest, _) = try state.request(of: .tab(SampleData.emitTab))
    #expect(oldest == SampleData.emitRequest)
  }

  @Test("完了の会話から戻ると、アイドルになる") func leavingDoneConversationMarksItRead() {
    let state = makeState()
    state.open(.detail(.tab(SampleData.ciTab)))
    #expect(state.agents.done.count == 2)
    state.path.removeLast()
    #expect(state.agents.done.map(\.title) == ["ドキュメント更新"])
    let tab = state.macs.all[SampleData.macMini]?.contents?.tab(SampleData.ciTab.id)
    #expect(tab?.activity?.state == .idle)
    #expect(tab?.activity?.changedAt == now.addingTimeInterval(-480))
  }

  @Test("ワークスペースの画面には、選んだ Mac の workspace が並ぶ") func listsWorkspacesOfSelectedMac() {
    let state = makeState()
    state.show(.workspaces)
    #expect(
      state.sections.map(\.name) == [
        "orbe-core", "api-gateway", "Home", "ghostty-fork", "api-docs", "notes",
      ])
    #expect(state.sections.allSatisfy { $0.mac == nil })
    state.select(SampleData.macMini)
    #expect(state.sections.map(\.name) == ["orbe-core", "orbe-remote-ios", "api-docs", "Home"])
    #expect(state.sections.first { $0.name == "api-docs" }?.tabs.isEmpty == true)
  }

  @Test("検索では、workspace とタブを絞り込み、画面を移ると検索の文字を消す") func searching() {
    let state = makeState()
    state.show(.workspaces)
    state.query = "zzz"
    #expect(state.sections.isEmpty)
    state.query = " レート "
    #expect(state.sections.map(\.name) == ["api-gateway"])
    #expect(state.sections.first?.tabs.map(\.title) == ["レート制限の調査"])
    state.query = "ci の"
    #expect(state.sections.map(\.mac) == ["Mac mini"])
    state.query = "~/DEV/ghostty"
    #expect(state.sections.first?.tabs.count == 2)
    state.open(.detail(.tab(SampleData.rendererTab)))
    #expect(state.query.isEmpty)
    state.path.removeLast()
    state.query = "a"
    state.show(.agents)
    #expect(state.query.isEmpty)
  }
}
