import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct OperationTests {
  struct Reply {
    let tab: TabRef
    let label: String
    var text: String?
    let notice: String
  }

  struct NotRequest: Error {
    let body: Detail.Body
  }

  let now = Date()

  func makeState(
    including extra: SampleData.Extra? = nil, failingOnce: Set<SampleMacs.Operation> = []
  ) -> AppState {
    let data = SampleData(now: now, including: extra)
    let now = now
    return AppState(macs: SampleMacs(data, failingOnce: failingOnce, now: { now }))
  }

  func detail(_ subject: Subject, in state: AppState) throws -> Detail {
    try #require(Detail(subject, in: state.macs))
  }

  func request(of subject: Subject, in state: AppState) throws -> (RequestRef, RequestContent) {
    let body = try detail(subject, in: state).body
    guard case .request(let ref, let content) = body else { throw NotRequest(body: body) }
    return (ref, content)
  }

  func choose(_ label: String, for subject: Subject, in state: AppState, text: String? = nil)
    throws -> Bool
  {
    let (ref, content) = try request(of: subject, in: state)
    let choice = try #require(content.choices.first { $0.label == label })
    return state.choose(choice, for: ref, content, text: text)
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
      let header = try detail(row.subject, in: state).header
      #expect(
        header
          == Detail.Header(
            workspace: row.workspace, title: row.title, agent: row.agent, mac: row.mac,
            state: status))
    }
  }

  @Test("質問に答えると、実行中に移り、その会話に残る") func answeringQuestionsStaysInConversation() throws {
    let state = makeState()
    let subject = Subject.tab(SampleData.gatewayTab)
    state.open(.detail(subject))
    let (ref, content) = try request(of: subject, in: state)
    let questions = SampleTexts.cleanupQuestions
    #expect(content == .questions(questions, choices: [SampleTexts.interrupt]))
    var draft = QuestionDraft(questions)
    #expect(draft.pick == .option("0"))
    draft.pick = .option("1")
    draft.move(to: 1)
    draft.pick = .freeText
    draft.freeText = "夜だけ消す"
    #expect(
      draft.answers == [
        QuestionAnswer(question: "0", value: .option("1")),
        QuestionAnswer(question: "1", value: .text("夜だけ消す")),
      ])
    state.submit(&draft, to: ref)
    #expect(state.path == [.detail(subject)])
    #expect(state.notice == "回答を送信しました")
    #expect(state.agents.waiting.count == 2)
    #expect(state.agents.working.first?.title == "deploy スクリプトの整理")
    #expect(state.agents.working.first?.since == now)
    let body = try detail(subject, in: state).body
    #expect(
      body == .content(.conversation(Conversation(prompt: "deploy スクリプトを整理して")), .working))
  }

  @Test("回答の送信に失敗すると、答えを残したまま画面にとどまり、再試行できる") func failedAnswerCanBeRetried() throws {
    let state = makeState(failingOnce: [.answer])
    let route = Route.detail(.tab(SampleData.gatewayTab))
    state.open(route)
    var draft = QuestionDraft(SampleTexts.cleanupQuestions)
    draft.pick = .option("1")
    draft.move(to: 1)
    draft.pick = .freeText
    draft.freeText = "夜だけ消す"
    let answers = try #require(draft.answers)
    state.submit(&draft, to: SampleData.gatewayRequest)
    #expect(draft.hasFailed)
    #expect(draft.answers == answers)
    #expect(state.path == [route])
    #expect(state.notice == nil)
    #expect(state.agents.waiting.count == 3)
    state.submit(&draft, to: SampleData.gatewayRequest)
    #expect(!draft.hasFailed)
    #expect(state.path == [route])
    #expect(state.notice == "回答を送信しました")
  }

  @Test(
    "答えると、その会話に残り、答えに応じた知らせが出て、待ちから実行中に移る",
    arguments: [
      Reply(tab: SampleData.emitTab, label: "今回のみ許可", notice: "許可しました"),
      Reply(tab: SampleData.emitTab, label: "常に許可（このプロジェクト）", notice: "許可しました"),
      Reply(tab: SampleData.emitTab, label: "拒否", notice: "拒否しました"),
      Reply(tab: SampleData.reconnectTab, label: "承認（編集ごとに確認）", notice: "承認しました"),
      Reply(
        tab: SampleData.reconnectTab, label: "修正を依頼", text: "間隔は 5 秒から", notice: "送信しました"),
    ])
  func answeringMovesToWorking(reply: Reply) throws {
    let state = makeState(including: .plan)
    let waitingCount = state.agents.waiting.count
    let subject = Subject.tab(reply.tab)
    state.open(.detail(subject))
    #expect(try choose(reply.label, for: subject, in: state, text: reply.text))
    #expect(state.path == [.detail(subject)])
    #expect(state.notice == reply.notice)
    #expect(try detail(subject, in: state).header.state == .working)
    #expect(state.agents.waiting.count == waitingCount - 1)
    #expect(state.agents.working.map(\.subject).contains(subject))
  }

  @Test("計画の修正を依頼すると、送った文が、その会話の直前の指示になる") func revisionBecomesPrompt() throws {
    let state = makeState(including: .plan)
    let subject = Subject.tab(SampleData.reconnectTab)
    #expect(try choose("修正を依頼", for: subject, in: state, text: "間隔は 5 秒から"))
    let body = try detail(subject, in: state).body
    #expect(body == .content(.conversation(Conversation(prompt: "間隔は 5 秒から")), .working))
  }

  @Test("1 つのタブで 2 件待っているとき、行からはその問い合わせが、タブからは古いほうが開く")
  func rowOpensItsOwnRequest() throws {
    let state = makeState(including: .secondRequest)
    let rows = state.agents.waiting.filter { $0.title == "emit API の移行" }
    let opened = try rows.map { try request(of: $0.subject, in: state).0 }
    #expect(opened == [SampleData.emitRequest, SampleData.adapterRequest])
    let (oldest, _) = try request(of: .tab(SampleData.emitTab), in: state)
    #expect(oldest == SampleData.emitRequest)
  }

  @Test(
    "2 件のうち 1 件に答えると、答えたほうだけが消え、残った問い合わせが、その場で出る",
    arguments: [
      (.request(SampleData.adapterRequest), SampleData.emitRequest),
      (.tab(SampleData.emitTab), SampleData.adapterRequest),
    ] as [(Subject, RequestRef)])
  func answeringOneShowsTheOther(subject: Subject, other: RequestRef) throws {
    let state = makeState(including: .secondRequest)
    let working = state.agents.working
    let conversation = Subject.tab(SampleData.emitTab)
    state.open(.detail(subject))
    #expect(try choose("今回のみ許可", for: subject, in: state))
    #expect(state.path == [.detail(conversation)])
    #expect(try request(of: conversation, in: state).0 == other)
    #expect(try detail(conversation, in: state).header.state == .waiting)
    let remaining = state.agents.waiting.filter { $0.title == "emit API の移行" }
    #expect(remaining.map(\.subject) == [.request(other)])
    #expect(state.agents.working == working)
  }

  @Test("ジョブの問い合わせに答えると、一覧へ戻り、その待ちが消える") func answeringJobRemovesIt() throws {
    let state = makeState()
    let working = state.agents.working
    let subject = Subject.request(SampleData.jobRequest)
    state.open(.detail(subject))
    #expect(try choose("今回のみ許可", for: subject, in: state))
    #expect(state.path.isEmpty)
    #expect(state.notice(on: nil) == "許可しました")
    #expect(state.agents.waiting.map(\.title) == ["deploy スクリプトの整理", "emit API の移行"])
    #expect(state.agents.working == working)
  }

  @Test("完了の会話に指示を送ると、その会話に残り、一覧へ戻った後も実行中のままになる") func instructingStartsWorking() throws {
    let state = makeState()
    let subject = Subject.tab(SampleData.docsTab)
    state.show(.workspaces)
    state.open(.detail(subject))
    #expect(state.instruct(SampleData.docsTab, "英語版も"))
    #expect(state.path == [.detail(subject)])
    #expect(state.notice == "送信しました")
    state.path = []
    #expect(state.root == .workspaces)
    let detail = try detail(subject, in: state)
    #expect(detail.header.state == .working)
    #expect(detail.body == .content(.conversation(Conversation(prompt: "英語版も")), .working))
  }

  @Test("中断・指示・会話の開始・登録に失敗すると、Mac のデータは変わらず、開いていた画面にとどまる") func failedOperationStaysOpen() {
    let state = makeState(failingOnce: [.answer, .instruct, .start, .register])
    let questions = RequestContent.questions([], choices: [SampleTexts.interrupt])
    let workspace = WorkspaceRef(mac: SampleData.macBookPro, id: SampleData.core.id)
    let registration = state.macs.scannedRegistration
    let attempts: [(Route, () -> Bool)] = [
      (
        .detail(.request(SampleData.gatewayRequest)),
        { state.choose(SampleTexts.interrupt, for: SampleData.gatewayRequest, questions) }
      ),
      (.detail(.tab(SampleData.docsTab)), { state.instruct(SampleData.docsTab, "お願い") }),
      (
        .newConversation(workspace),
        { state.start(in: workspace, agent: "claude", prompt: "直して") }
      ),
      (.confirmMac(registration), { state.register(registration, deviceName: "iPhone") }),
    ]
    let macs = state.macs.all
    for (route, attempt) in attempts {
      state.path = [route]
      #expect(!attempt())
      #expect(state.macs.all == macs)
      #expect(state.path == [route])
      #expect(state.notice == nil)
    }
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

  @Test("始めた会話は、その場で開き、その workspace の最後のタブになる") func newConversationBecomesLastTab() throws {
    let state = makeState()
    state.show(.workspaces)
    let workspace = WorkspaceRef(mac: SampleData.macMini, id: SampleData.core.id)
    state.openNewConversation(in: workspace)
    #expect(state.start(in: workspace, agent: "harness", prompt: "直して"))
    #expect(state.selectedMac?.id == SampleData.macMini)
    let row = try #require(state.sections.first { $0.id == workspace }?.tabs.last)
    #expect(state.path == [.detail(.tab(row.id))])
    #expect(
      try detail(.tab(row.id), in: state).body
        == .content(.conversation(Conversation(prompt: "直して")), .working))
    state.path = []
    #expect(state.root == .workspaces)
    #expect(row.title == "直して")
    #expect(row.activity == Mac.Activity(agent: "claude", state: .working, changedAt: now))
    #expect(state.agents.working.first?.title == "直して")
  }

  @Test("Mac を登録すると、その Mac が選ばれ、解除すると、その Mac の項目が一覧から消える") func registeringAndUnregistering() {
    let state = makeState()
    state.show(.workspaces)
    let registration = state.macs.scannedRegistration
    state.path = [.settings(), .addMac, .confirmMac(registration)]
    #expect(state.register(registration, deviceName: "iPhone"))
    #expect(state.notice == "Mac Studio を登録しました")
    #expect(state.path.isEmpty)
    #expect(state.selectedMac?.name == "Mac Studio")
    #expect(state.sections.map(\.name) == ["Home"])
    #expect(state.register(registration, deviceName: "iPhone"))
    #expect(state.macs.all.map(\.name) == ["MacBook Pro", "Mac mini", "Mac Studio"])
    state.unregister(registration.macID)
    #expect(state.notice == "登録を解除しました")
    #expect(state.selectedMac?.name == "MacBook Pro")
    state.unregister(SampleData.macMini)
    #expect(state.agents.waiting.map(\.title) == ["deploy スクリプトの整理", "emit API の移行"])
    #expect(state.agents.waiting.allSatisfy { $0.mac == nil })
    state.unregister(SampleData.macBookPro)
    #expect(state.selectedMac == nil)
    #expect(state.sections.isEmpty)
  }
}
