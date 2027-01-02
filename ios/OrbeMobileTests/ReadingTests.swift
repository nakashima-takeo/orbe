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
    let prompt = Detail.Content.conversation(Conversation("直して").inProgress)
    #expect(try await read(.row("working", agent: "agy"), reply(nil)) == prompt)
    link.replace([.row("done", at: 1, agent: "agy")])
    #expect(
      try state.detail(.tab(tab)).body
        == .content(
          .conversation(Conversation("直して").inProgress), .reply(tab)))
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
    let pending = Conversation("直して", response: response).followed(by: prompt)
    await wait { macs.conversation(of: tab) == .loaded(pending) }
    #expect(state.show()?.body == .content(.conversation(pending), .reply(tab)))
    let busy = RemoteState.Tab.row("idle", at: 1, agent: agent, acceptsInstruction: false)
    link.replace([busy])
    await wait { macs.all.tab(tab) == Mac.Tab(busy) }
    #expect(state.show()?.body == .content(.conversation(pending), .reply(tab)))
    #expect(link.reads == 1)
    link.conversations = [
      .success(
        .init(
          prompt: .init(text: prompt, truncated: false),
          response: response.map { .init(text: $0, truncated: false, answersPrompt: false) }))
    ]
    link.replace([.row("working", at: 2, agent: agent)])
    await operation.value
    await wait { link.reads >= 2 }
    reading.cancel()
    await reading.value
    #expect(link.reads == 2)
    #expect(state.show()?.body == .content(.conversation(pending), .working))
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
    "初回接続失敗の文は既読後の再読でも保持し、次の接続開始・休眠・ジョブ使用中で消す",
    arguments: [
      RemoteState.Tab.row("working", at: 6, kind: "harness"),
      .row(nil, kind: "harness", isDormant: true, acceptsInstruction: false),
      .row(nil, kind: "harness", heldByJob: true, acceptsInstruction: false),
    ])
  func keepsConnectFailureUntilNextState(next: RemoteState.Tab) async throws {
    let empty = RemoteConversation(prompt: nil, response: nil)
    let cleared = RemoteState.Tab.row(nil, kind: "harness")
    let failure = Detail.Content.conversation(Conversation(message: "接続に失敗しました"))
    for row in [RemoteState.Tab.connectFailure(), cleared, cleared] {
      #expect(try await read(row, .success(empty)) == failure)
    }
    _ = try await read(next, .success(empty))
    let isWorking = next.agentState == "working"
    #expect(
      macs.conversation(of: tab)
        == .loaded(Conversation(isAwaitingResponse: true, isInProgress: isWorking)))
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

extension ReadingTests {
  enum FailedStartExit: CaseIterable {
    case leaveToList, suspend, retry, replaceStart
  }

  @Test(
    "ハーネス開始の失敗画面から離脱・背面移行・送信し直し・同長置換すると、同一試行の未読完了を既読にし、送信し直し時だけ開始行を消す",
    arguments: FailedStartExit.allCases)
  func marksFailedHarnessStartReadOnExit(exit: FailedStartExit) async throws {
    let startID = UUID()
    let startRef = StartRef(mac: tab.mac, id: startID)
    var failure = RemoteState.Tab.connectFailure(at: 5)
    failure.startId = startID
    let at = try #require(failure.stateChangedAt)
    let startRow = RemoteState.Start(
      startId: startID, workspaceId: failure.workspaceId, agent: "harness", state: "failed",
      startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)), promptExcerpt: "直して",
      message: "アダプタが見つかりません。", stateChangedAt: at)
    let nextTab = RemoteState.Tab.row("working", at: 6, id: 2, kind: "harness")

    link.replace([failure, nextTab], starts: [startRow])
    state.resume()
    state.open(.detail(.start(startRef)))
    let detail = try #require(state.show())
    #expect(detail.completionAt == at.date)

    let workspace = WorkspaceRef(mac: tab.mac, id: failure.workspaceId)
    switch exit {
    case .leaveToList:
      state.open(.worktreeSources(.retry(startRef, in: workspace)))
      _ = state.path.popLast()
      #expect(link.marks.isEmpty)
      state.path = []
    case .suspend: break
    case .retry:
      let retryTarget = Opening.Target.retry(startRef, in: workspace)
      state[opening: retryTarget].text = "もう一度直して"
      link.started = .success(.init(outcome: .started, tabId: nextTab.tabId))
      await state.start(retryTarget, at: .folder, agent: "harness")
      #expect(state.path == [.detail(.tab(TabRef(mac: tab.mac, id: nextTab.tabId)))])
    case .replaceStart:
      state.path = [.detail(.start(StartRef(mac: tab.mac, id: UUID())))]
    }
    await state.suspend()

    #expect(link.marks == [MarkReadRequest(tabId: tab.id, stateChangedAt: at)])
    #expect(link.dismissed == (exit == .retry ? [startID] : []))
  }

  @Test("接続中からの離脱や未表示の失敗、別試行や時刻欠落の失敗では既読にせず、通常タブの読取確認も維持する")
  func doesNotMarkFailedHarnessStartReadWhenStartingOrDifferentAttempt() async throws {
    let startID = UUID()
    let startRef = StartRef(mac: tab.mac, id: startID)
    var working = RemoteState.Tab.row("working", at: 4, kind: "harness", acceptsInstruction: false)
    working.startId = startID
    var failure = RemoteState.Tab.connectFailure(at: 5)
    failure.startId = startID
    let at = try #require(failure.stateChangedAt)
    let startingRow = RemoteState.Start(
      startId: startID, workspaceId: failure.workspaceId, agent: "harness", state: "starting",
      startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)), promptExcerpt: "直して")
    let failedRow = RemoteState.Start(
      startId: startID, workspaceId: failure.workspaceId, agent: "harness", state: "failed",
      startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)), promptExcerpt: "直して",
      message: "アダプタが見つかりません。", stateChangedAt: at)
    let untimedFailedRow = RemoteState.Start(
      startId: startID, workspaceId: failure.workspaceId, agent: "harness", state: "failed",
      startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)), promptExcerpt: "直して",
      message: "取り消しました。")
    func openAndLeave(
      _ subject: Subject, tabs: [RemoteState.Tab], starts: [RemoteState.Start],
      beforeLeaving: () -> Void = {}
    ) async {
      link.status = .connected
      link.replace(tabs, starts: starts)
      state.resume()
      state.open(.detail(subject))
      state.show()
      beforeLeaving()
      state.path = []
      await state.suspend()
      #expect(link.marks.isEmpty)
    }

    await openAndLeave(.start(startRef), tabs: [working], starts: [startingRow])
    await openAndLeave(.start(startRef), tabs: [working], starts: [startingRow]) {
      link.replace([failure], starts: [failedRow])
    }
    await openAndLeave(.start(startRef), tabs: [], starts: [startingRow]) {
      link.replace([failure], starts: [failedRow])
    }
    var otherAttempt = RemoteState.Tab.connectFailure(at: 6)
    otherAttempt.startId = startID
    await openAndLeave(.start(startRef), tabs: [otherAttempt], starts: [failedRow])
    await openAndLeave(.start(startRef), tabs: [failure], starts: [untimedFailedRow])
    await openAndLeave(.tab(tab), tabs: [.row("done", at: 5)], starts: [])
  }

  @Test(
    "信頼確認の失敗理由を表示して離れるか背面へ移ると、裏の会話取得が未完了でも同一試行を既読にする",
    arguments: [true, false], [true, false])
  func marksHarnessTrustConfirmationReadWithoutConversationRPC(
    leavesToList: Bool, viaStart: Bool
  ) async throws {
    let startID = UUID()
    let startRef = StartRef(mac: tab.mac, id: startID)
    var failure = RemoteState.Tab.connectFailure(at: 5)
    let at = try #require(failure.stateChangedAt)
    let reason = "信頼していないリポジトリです。"
    if viaStart {
      failure.startId = startID
      let startRow = RemoteState.Start(
        startId: startID, workspaceId: failure.workspaceId, agent: "harness", state: "not_started",
        startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)), promptExcerpt: "直して",
        message: reason, stateChangedAt: at)
      link.replace([failure], starts: [startRow])
      state.resume()
      state.open(.detail(.start(startRef)))
    } else {
      link.replace([failure])
      link.started = .success(
        .init(outcome: .notStarted, tabId: tab.id, message: reason, stateChangedAt: at))
      let workspace = WorkspaceRef(mac: tab.mac, id: failure.workspaceId)
      state.resume()
      state.open(.newConversation(workspace))
      state[opening: .new(in: workspace)].text = "直して"
      await state.start(.new(in: workspace), at: .folder, agent: "harness")
      #expect(state.path == [.detail(.tab(tab))])
    }
    let detail = try #require(state.show())
    #expect(detail.displayedFailureAt == at.date)
    #expect(macs.conversation(of: tab) == .loading)

    if leavesToList { state.path = [] }
    await state.suspend()
    #expect(link.marks == [MarkReadRequest(tabId: tab.id, stateChangedAt: at)])
  }

  @Test("未確認見出し付きの信頼確認や別試行へ進んだタブでは、会話未読のまま既読にしない")
  func doesNotMarkUnverifiedOrDifferentAttemptTrustConfirmationRead() async throws {
    let startID = UUID()
    let startRef = StartRef(mac: tab.mac, id: startID)
    var failure = RemoteState.Tab.connectFailure(at: 5)
    failure.startId = startID
    let at = try #require(failure.stateChangedAt)
    var cleared = RemoteState.Tab.row(nil, kind: "harness")
    cleared.startId = startID
    var otherAttempt = RemoteState.Tab.connectFailure(at: 6)
    otherAttempt.startId = startID
    let startRow = RemoteState.Start(
      startId: startID, workspaceId: failure.workspaceId, agent: "harness", state: "not_started",
      startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)), promptExcerpt: "直して",
      message: "信頼していないリポジトリです。", stateChangedAt: at)

    func leaveAfterShowing(_ initial: RemoteState.Tab, then next: RemoteState.Tab? = nil) async {
      link.status = .connected
      link.replace([initial], starts: [startRow])
      state.resume()
      state.open(.detail(.start(startRef)))
      let shown = state.show()
      if initial.agentState == nil { #expect(shown?.displayedFailureAt == nil) }
      if let next { link.replace([next], starts: [startRow]) }
      state.path = []
      await state.suspend()
      #expect(link.marks.isEmpty)
    }

    await leaveAfterShowing(cleared)
    await leaveAfterShowing(cleared, then: failure)
    await leaveAfterShowing(failure, then: otherAttempt)
  }
}
