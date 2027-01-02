import Foundation
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

@MainActor struct DetailTests {
  struct MacOnlyWait {
    let extra: SampleData.Extra
    let title: String
    var tab: TabRef?
    let content: Detail.Content
  }

  struct StoppedTab {
    let extra: SampleData.Extra
    let tab: TabRef
    let body: Detail.Body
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
          Conversation("ビルドの警告をなくして").inProgress,
          heading: "npm install --save-dev remark-lint")),
      MacOnlyWait(
        extra: .macOnlyWithoutScreen, title: "リンク切れの確認",
        content: .permission(SampleTexts.linkCheck)),
    ])
  func requestAnswerableOnlyOnMac(wait: MacOnlyWait) throws {
    let state = AppState.sample(including: wait.extra)
    let row = try #require(state.agents.waiting.first { $0.title == wait.title })
    let guide = "MacBook Pro で回答してください"
    #expect(row.message == guide)
    for subject in [row.subject] + (wait.tab.map { [.tab($0)] } ?? []) {
      #expect(try state.detail(subject).body == .content(wait.content, .answerOnMac(guide)))
    }
  }

  @Test("Mac でだけ答えられる待ちが先に出ていても、タブからは、アプリから答えられる問い合わせを開く")
  func tabPrefersAnswerableRequest() throws {
    var data = SampleData(now: Date())
    data.macs[0].contents?.requests.append(
      Mac.Request(
        id: "subagent", owner: .tab(SampleData.emitTab.id), agent: "claude",
        heading: "rm -rf tmp/cache", raisedAt: Date(timeIntervalSince1970: 0), isAnswerable: false))
    let state = AppState(macs: SampleMacs(data))
    #expect(
      try state.detail(.tab(SampleData.emitTab)).body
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
              "emit API の説明を README と docs に追記して", response: SampleTexts.docsResponse)),
          .reply(SampleData.docsTab))
      ),
      (
        SampleData.rateTab,
        .content(
          .conversation(
            Conversation("429 が急に増えた原因を調べて", response: SampleTexts.rateResponse)),
          .reply(SampleData.rateTab))
      ),
      (SampleData.ciTab, .content(.screen(SampleTexts.ciScreen), .reply(SampleData.ciTab))),
      (SampleData.serverTab, .content(.screen(SampleTexts.serverScreen), nil)),
    ] as [(TabRef, Detail.Body)])
  func tabWithoutRequest(tab: TabRef, body: Detail.Body) throws {
    #expect(try AppState.sample().detail(.tab(tab)).body == body)
  }

  @Test(
    "開いた画面の見出しには、タブの状態を出し、シェルには出さない",
    arguments: [
      (SampleData.emitTab, .waiting), (SampleData.ciTab, .done(message: nil)),
      (SampleData.nightTab, .working), (SampleData.rateTab, .idle), (SampleData.serverTab, nil),
    ] as [(TabRef, Mac.AgentState?)])
  func headerShowsState(tab: TabRef, state: Mac.AgentState?) throws {
    #expect(try AppState.sample().detail(.tab(tab)).header.state == state)
  }

  @Test("実行中の会話にも、前の指示への応答を出す") func workingConversationKeepsResponse() throws {
    #expect(
      try AppState.sample().detail(.tab(SampleData.nightTab)).body
        == .content(
          .conversation(
            Conversation(
              "昨夜のテストが失敗した原因を調べて", response: "夜間テストの一覧を docs/nightly.md にまとめました。",
              answersPrompt: false
            ).inProgress), .working))
  }

  @Test(
    "休眠中のエージェントには会話と入力欄を、応答の無い完了には届いた文を、指示を受け付けないタブには理由を出す",
    arguments: [
      StoppedTab(
        extra: .dormantTab, tab: SampleData.dormantTab,
        body: .content(
          .conversation(
            Conversation("起動に時間がかかる原因を調べて", response: SampleTexts.dormantResponse)),
          .reply(SampleData.dormantTab, note: "休眠中です。指示を送信すると、会話を再開します。"))
      ),
      StoppedTab(
        extra: .olderResponse, tab: SampleData.olderTab,
        body: .content(
          .conversation(
            Conversation(
              prompt: Excerpt(
                text: "今度は、設定画面の文言を見直して。長い説明は 2 行までに収めて", isTruncated: true),
              response: Conversation.Response(
                text: Excerpt(text: SampleTexts.docsResponse, isTruncated: true),
                answersPrompt: false),
              message: "API のエラーで停止しました。")),
          .reply(SampleData.olderTab))
      ),
      StoppedTab(
        extra: .blockedTab, tab: SampleData.blockedTab,
        body: .content(.screen(SampleTexts.blockedScreen), .status("現在、指示を受け付けていません"))
      ),
    ])
  func tabNotRunning(stopped: StoppedTab) throws {
    let state = AppState.sample(including: stopped.extra)
    #expect(try state.detail(.tab(stopped.tab)).body == stopped.body)
  }

  @Test("ハーネスの初回接続に失敗したときは、失敗の理由と指示を受け付けていないことを表示する")
  func connectFailureStatus() async throws {
    let row = RemoteState.Tab.connectFailure()
    let link = FakeLink(.sample(), tabs: [row])
    link.conversations = [.success(.init(prompt: nil, response: nil))]
    let macs = try RemoteMacs.connected(to: link)
    let tab = TabRef(mac: link.mac.id, id: row.tabId)
    await macs.read(.conversation(tab))
    let detail = try AppState(macs: macs).detail(.tab(tab))
    #expect(
      detail.body
        == .content(
          .conversation(Conversation(message: "接続に失敗しました")), .status("現在、指示を受け付けていません")))
  }

  @Test(
    "前の指示への応答は、実行中か待ちの間だけ、直前の指示の前に置き、応答が無いまま止まると、休眠した後も、直前の指示を先に出す",
    arguments: [
      (.row("working"), true), (.row("waiting"), true), (.row("done", message: "停止しました"), false),
      (.row(nil, isDormant: true), false),
    ] as [(RemoteState.Tab, Bool)])
  func olderResponseOrder(row: RemoteState.Tab, showsResponseFirst: Bool) async throws {
    let link = FakeLink(.sample(), tabs: [row])
    link.conversations = [
      .success(
        RemoteConversation(
          prompt: .init(text: "続けて", truncated: false),
          response: .init(text: "前の応答", truncated: false, answersPrompt: false)))
    ]
    let macs = try RemoteMacs.connected(to: link)
    let tab = TabRef(mac: link.mac.id, id: row.tabId)
    await macs.read(.conversation(tab))
    guard
      case .content(.conversation(let conversation, let heading, _), _) =
        try AppState(macs: macs).detail(.tab(tab)).body
    else {
      Issue.record("会話が出ません")
      return
    }
    #expect(
      Detail.Exchange(conversation, heading: heading).showsResponseFirst == showsResponseFirst)
  }

  @Test("ジョブが使用中のタブは、確認待ちの間も、使用中であることを示す", arguments: [true, false])
  func tabHeldByJob(isWaiting: Bool) throws {
    var data = SampleData(now: Date())
    let tab = SampleData.rateTab
    let index = try #require(data.macs[0].contents?.tabs.firstIndex { $0.id == tab.id })
    data.macs[0].contents?.tabs[index].kind = .harness
    data.macs[0].contents?.tabs[index].isHeldByJob = true
    data.macs[0].contents?.tabs[index].acceptsInstruction = false
    if isWaiting { data.macs[0].contents?.tabs[index].activity?.state = .waiting }
    let state = AppState(macs: SampleMacs(data))
    let conversation = Conversation("429 が急に増えた原因を調べて", response: SampleTexts.rateResponse)
    #expect(
      try state.detail(.tab(tab)).body
        == .content(
          .conversation(isWaiting ? conversation.inProgress : conversation),
          .status("ジョブが使用中です")))
  }

  @Test("新しい指示の送信中は、前の完了の文を出さない") func sendingHidesMessage() async throws {
    let macs = HeldMacs(SampleData(now: Date(), including: .olderResponse))
    let state = AppState(macs: macs)
    let tab = SampleData.olderTab
    let operation = Task { await state.instruct(tab, "続けて") }
    await macs.waitUntilHeld()
    guard case .content(.conversation(let conversation, _, _), _) = try state.detail(.tab(tab)).body
    else {
      Issue.record("会話が出ません")
      return
    }
    #expect(conversation.message == nil)
    #expect(conversation.prompt != nil)
    await macs.finish(operation)
  }

  @Test("バックグラウンドの作業の、Mac でだけ答えられる問い合わせには、見出しと作業フォルダーを出す") func backgroundRequestOnMac() throws {
    let state = AppState.sample(including: .backgroundOnMac)
    #expect(
      try state.detail(.request(SampleData.backgroundRequest)).body
        == .content(
          .conversation(
            Conversation(), heading: "swift test --filter EmitTests", folder: "/Users/me/dev/orbe"),
          .answerOnMac("MacBook Pro で回答してください")))
  }

  @Test("バックグラウンドの作業の問い合わせは、作業フォルダーとともに行から開き、回答すると一覧に戻る")
  func backgroundRequest() async throws {
    let state = AppState.sample(including: .scopedPermission)
    let subject = Subject.request(SampleData.scopedRequest)
    let row = try #require(state.agents.waiting.first { $0.subject == subject })
    #expect(!row.isJob)
    #expect(try state.request(of: row.subject).1 == .permission(SampleTexts.scoped))
    #expect(try state.request(of: .tab(SampleData.emitTab)).0 == SampleData.emitRequest)
    state.open(.detail(row.subject))
    try await state.choose("今後も許可", for: row.subject)
    #expect(state.path.isEmpty)
  }
}
