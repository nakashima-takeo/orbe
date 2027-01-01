import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

@MainActor struct ReadingTests {
  let link: FakeLink
  let macs: RemoteMacs
  let state: AppState
  let tab: TabRef

  init() throws {
    link = FakeLink(.sample())
    macs = try .connected(to: link)
    state = AppState(macs: macs)
    tab = TabRef(mac: link.mac.id, id: 1)
  }

  func reply(
    _ response: String?, answersPrompt: Bool = true
  ) -> Result<RemoteConversation, RequestFailure> {
    .success(
      RemoteConversation(
        prompt: .init(text: "直して", truncated: false),
        response: response.map { .init(text: $0, truncated: false, answersPrompt: answersPrompt) }))
  }

  func read(
    _ row: RemoteState.Tab, _ conversation: Result<RemoteConversation, RequestFailure>
  ) async throws -> Detail.Content? {
    link.replace([row])
    link.conversations = [conversation]
    await macs.read(.conversation(tab))
    guard case .content(let content, _) = try state.detail(.tab(tab)).body else { return nil }
    return content
  }

  func load(_ subject: Subject) async throws {
    for source in try state.detail(subject).sources { await macs.read(source) }
  }

  @Test("問い合わせは、読み終えるまで読み込み中か接続できない理由を示し、読むと中身を出し、答えを、書いた文とともに送る")
  func loadsAndAnswersRequest() async throws {
    let subject = Subject.tab(tab)
    link.state = RemoteState(
      workspaces: [.sample], tabs: [.row("waiting")], requests: [.permission("a", kind: "plan")])
    link.contents["a"] = RemoteRequestContent(
      requestId: "a", planTitle: "計画",
      materials: [.init(kind: "text", text: "# 計画", truncated: false)], omittedMaterials: 0,
      choices: [.init(optionId: "revise", label: "修正を依頼", kind: "reject", requiresText: true)])
    #expect(try state.detail(subject).body == .content(.loading, nil))
    link.status = .unreachable(.noResponse)
    #expect(
      try state.detail(subject).body
        == .content(.message("MacBook Pro に接続できないため、表示できません。"), nil))
    link.status = .connected
    try await load(subject)
    try await state.choose("修正を依頼", for: subject, text: "間隔は 5 秒から")
    #expect(
      link.answers == [
        RemoteRequestAnswer(requestId: "a", optionId: "revise", text: "間隔は 5 秒から")
      ])
  }

  @Test("記録の無い会話には端末の文字を出し、応答を渡さないエージェントには、完了とアイドルなら端末の文字を、実行中なら直前の指示を出す")
  func screenInsteadOfMissingResponse() async throws {
    let prompt = Detail.Content.conversation(Conversation("直して"))
    #expect(try await read(.row("working", agent: "agy"), reply(nil)) == prompt)
    link.replace([.row("done", at: 1, agent: "agy")])
    #expect(
      try state.detail(.tab(tab)).body
        == .content(
          .conversation(Conversation(prompt: Excerpt(text: "直して"), isAwaitingResponse: true)),
          .reply(tab)))
    for row in [
      RemoteState.Tab.row("done", at: 1, agent: "agy"), .row("idle", at: 1, agent: "agy"),
    ] {
      link.replace([row])
      for _ in 1...2 { try await load(.tab(tab)) }
      #expect(try state.detail(.tab(tab)).body == .content(.screen("$ ls"), .reply(tab)))
    }
    link.conversations = [.success(RemoteConversation(prompt: nil, response: nil))]
    link.replace([.row("working", at: 2)])
    for _ in 1...2 { try await load(.tab(tab)) }
    #expect(try state.detail(.tab(tab)).body == .content(.screen("$ ls"), .working))
  }

  @Test(
    "端末で指示の受付可否だけが変わっても、実行中に変わるまで送信した指示と応答待ちを維持する",
    arguments: [("agy", nil), ("claude", "前の応答")] as [(String, String?)])
  func sentInstructionStays(agent: String, response: String?) async {
    link.replace([.row("idle", at: 1, agent: agent)])
    link.conversations = [reply(response)]
    state.open(.detail(.tab(tab)))
    let reading = Task { await macs.keepReading(.conversation(tab)) }
    await wait { macs.conversation(of: tab) == .loaded(Conversation("直して", response: response)) }
    link.replies = [.success(SendInstructionReply(outcome: .sent))]
    let prompt = "更新してください"
    let operation = Task { await state.instruct(tab, prompt) }
    let pending = Conversation(prompt: Excerpt(text: prompt), isAwaitingResponse: true)
    await wait { macs.conversation(of: tab) == .loaded(pending) }
    #expect(state.show()?.body == .content(.conversation(pending), .reply(tab)))
    let busy = RemoteState.Tab.row("idle", at: 1, agent: agent, acceptsInstruction: false)
    link.replace([busy])
    await wait { macs.all.tab(tab) == Mac.Tab(busy) }
    #expect(state.show()?.body == .content(.conversation(pending), .reply(tab)))
    #expect(link.reads == 1)
    link.conversations = [
      .success(.init(prompt: .init(text: prompt, truncated: false), response: nil))
    ]
    link.replace([.row("working", at: 2, agent: agent)])
    await operation.value
    await wait { link.reads >= 2 }
    reading.cancel()
    await reading.value
    #expect(link.reads == 2)
    #expect(state.show()?.body == .content(.conversation(Conversation(prompt)), .working))
  }

  @Test(
    "直前の指示への応答が無い完了には、一覧に届いた文を出し、既読になっても、読み直しても残す",
    arguments: [(nil, true), ("前の応答", false), ("応答", true)] as [(String?, Bool)])
  func keepsMessage(response: String?, answersPrompt: Bool) async throws {
    let reply = reply(response, answersPrompt: answersPrompt)
    func message(_ row: RemoteState.Tab) async throws -> String? {
      guard case .conversation(let conversation, _, _) = try await read(row, reply) else {
        return nil
      }
      return conversation.message
    }
    let text = response == nil || !answersPrompt ? "API のエラーで停止しました。" : nil
    #expect(try await message(.row("done", at: 1, message: "API のエラーで停止しました。")) == text)
    #expect(try await message(.row("idle", at: 1)) == text)
    #expect(try await message(.row("idle", at: 1)) == text)
    #expect(try await message(.row("idle", at: 2)) == nil)
  }

  @Test(
    "初回接続失敗の文は既読後の再読でも保持し、次の接続開始か休眠で消す",
    arguments: [
      RemoteState.Tab.row("working", at: 6, kind: "harness"),
      .row(nil, kind: "harness", isDormant: true, acceptsInstruction: false),
    ])
  func keepsConnectFailureUntilNextState(next: RemoteState.Tab) async throws {
    let empty = RemoteConversation(prompt: nil, response: nil)
    let cleared = RemoteState.Tab.row(nil, kind: "harness")
    let failure = Detail.Content.conversation(Conversation(message: "接続に失敗しました"))
    for row in [RemoteState.Tab.connectFailure(), cleared, cleared] {
      #expect(try await read(row, .success(empty)) == failure)
    }
    _ = try await read(next, .success(empty))
    #expect(macs.conversation(of: tab) == .loaded(Conversation(isAwaitingResponse: true)))
  }

  @Test(
    "再接続時に指示を受け付けるか指示が変わっていれば、応答がなくても初回接続失敗の文を消す",
    arguments: [(true, "別の指示"), (true, "直して"), (false, "別の指示")])
  func dropsConnectFailureOnReconnect(accepts: Bool, prompt: String) async throws {
    _ = try await read(.connectFailure(), reply(nil))
    let row = RemoteState.Tab.row(nil, kind: "harness", acceptsInstruction: accepts)
    let current = RemoteConversation(prompt: .init(text: prompt, truncated: false), response: nil)
    let expected = Conversation(prompt: Excerpt(text: prompt), isAwaitingResponse: true)
    #expect(try await read(row, .success(current)) == .conversation(expected))
  }

  @Test("既読後に直前の指示への応答を受け取ると完了の文を消す")
  func responseReplacesMessageAfterClearing() async throws {
    _ = try await read(.connectFailure(), reply(nil))
    let cleared = RemoteState.Tab.row(nil, kind: "harness")
    for answersPrompt in [false, true] {
      let content = try await read(cleared, reply("応答", answersPrompt: answersPrompt))
      guard case .conversation(let conversation, _, _) = content else {
        Issue.record("会話が表示されません")
        return
      }
      #expect(conversation.message == (answersPrompt ? nil : "接続に失敗しました"))
    }
  }

  @Test("既読後に画面を開き直すと、初回接続失敗の文を引き継がない")
  func forgetsConnectFailureOnReopening() async throws {
    let empty = RemoteConversation(prompt: nil, response: nil)
    _ = try await read(.connectFailure(), .success(empty))
    _ = try await read(.row(nil, kind: "harness"), .success(empty))
    #expect(macs.conversation(of: tab) == .loaded(Conversation(message: "接続に失敗しました")))
    let nextRead = link.reads + 1
    let reading = Task { await macs.keepReading(.conversation(tab)) }
    await wait { link.reads == nextRead }
    reading.cancel()
    await reading.value
    #expect(macs.conversation(of: tab) == .loaded(Conversation(isAwaitingResponse: true)))
  }

  @Test("端末の文字を出す完了は、端末の文字を読めた後にだけ既読にする") func marksShownScreen() async throws {
    _ = try await read(.row("done", at: 5, agent: "agy"), reply(nil))
    macs.markRead(tab)
    for _ in 0..<20 { await Task.yield() }
    #expect(link.marks.isEmpty)
    await macs.read(.screen(tab))
    macs.markRead(tab)
    for _ in 0..<20 { await Task.yield() }
    #expect(link.marks.count == 1)
  }

  @Test("会話を読んだ後に届いた次の完了は、端末の文字だけを読んだときも既読にする") func marksNextDone() async throws {
    _ = try await read(.row("done", at: 5), reply("応答"))
    link.replace([.row("done", at: 9)])
    macs.markRead(tab)
    for _ in 0..<20 { await Task.yield() }
    #expect(link.marks.isEmpty)
    await macs.read(.screen(tab))
    macs.markRead(tab)
    for _ in 0..<20 { await Task.yield() }
    #expect(link.marks.count == 1)
  }
}
