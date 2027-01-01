import Foundation
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

@MainActor struct SendingTests {
  let macs: HeldMacs
  let state: AppState
  let docs = Subject.tab(SampleData.docsTab)
  let allow = SampleTexts.permissionChoices[0]
  let workspace = WorkspaceRef(mac: SampleData.macBookPro, id: SampleData.core.id)

  init() {
    macs = HeldMacs(SampleData(now: Date()))
    state = AppState(macs: macs)
  }

  func instruct(_ text: String = "英語版も") -> Task<Void, Never> {
    Task { await state.instruct(SampleData.docsTab, text) }
  }

  func start(_ agent: String = "claude") -> Task<Void, Never> {
    Task { await state.start(in: workspace, agent: agent) }
  }

  @Test("送信中は、同じ対象への 2 回目を送らず、終わると送れる") func sendsOnce() async {
    let first = Task { await state.choose(allow, for: SampleData.emitRequest) }
    await macs.waitUntilHeld()
    #expect(state.isSending(.answer(SampleData.emitRequest)))
    #expect(
      SampleTexts.permissionChoices.filter { state.isSending($0, for: SampleData.emitRequest) }
        == [allow])
    await state.choose(allow, for: SampleData.emitRequest)
    #expect(macs.calls == 1)
    await macs.finish(first, with: .noResponse)
    #expect(!state.isSending(.answer(SampleData.emitRequest)))
    #expect(state.failure(of: .answer(SampleData.emitRequest)) == .noResponse)
    let second = Task { await state.choose(allow, for: SampleData.emitRequest) }
    await macs.finish(second)
    #expect(state.failure(of: .answer(SampleData.emitRequest)) == nil)
    #expect(macs.calls == 2)
  }

  @Test("送信中に画面を離れると、成功しても画面は移らず、送ったことだけを知らせる") func successAfterLeaving() async {
    state.open(.detail(docs))
    let operation = instruct()
    await macs.waitUntilHeld()
    state.path = [.settings()]
    await macs.finish(operation)
    #expect(state.path == [.settings()])
    #expect(state.notice == Notice(text: "送信しました"))
  }

  @Test("画面を離れた後に失敗すると、対象と理由を知らせに出し、書いた文を残す") func failureAfterLeaving() async {
    state.open(.newConversation(workspace))
    state[opening: workspace].text = "直して"
    let operation = Task { await state.start(in: workspace, agent: "codex") }
    await macs.waitUntilHeld()
    state.path = []
    await macs.finish(operation, with: .refused(reason: "フォルダーがありません。"))
    #expect(state.notice == Notice(text: "「orbe-core」: フォルダーがありません。", kind: .warning))
    #expect(state[opening: workspace].text == "直して")
    #expect(state[opening: workspace].agent == "codex")
    state.dismissNotice()
    #expect(state.notice == nil)
  }

  @Test(
    "応答が届かなかった送り直しには同じ ID を使い、結果が届いた後のやり直しには新しい ID を使う",
    arguments: [
      (.noResponse, true), (.unreachable(.noAnswer), true), (.unconfirmed, false),
      (.unavailable, false),
    ] as [(Failure, Bool)], [false, true])
  func reusesAttempt(result: (failure: Failure, isSame: Bool), isNew: Bool) async {
    for _ in 1...2 { await macs.finish(isNew ? start() : instruct(), with: result.failure) }
    #expect(Set(macs.attempts).count == (result.isSame ? 1 : 2))
  }

  @Test("文かエージェントを変えるか、タブの状態が変わった後に送ると、新しい ID になる") func changedInstructionIsNewAttempt() async {
    await macs.finish(instruct(), with: .noResponse)
    await macs.finish(instruct("英語版を"), with: .noResponse)
    #expect(Set(macs.attempts).count == 2)
    _ = try? await macs.sample.instruct(SampleData.docsTab, "Mac からの指示", attempt: UUID())
    await macs.finish(instruct("英語版を"), with: .noResponse)
    #expect(Set(macs.attempts).count == 3)
    await macs.finish(start("claude"), with: .noResponse)
    await macs.finish(start("codex"), with: .noResponse)
    #expect(Set(macs.attempts).count == 5)
  }

  @Test("指示の送信中にタブが受け付けない状態になっても、結果が出るまで入力欄のままにし、失敗したら知らせに出す")
  func keepsComposerWhileSending() async throws {
    let tab = SampleData.ciTab
    let screen = Detail.Content.screen(SampleTexts.ciScreen)
    state.open(.detail(.tab(tab)))
    let operation = Task { await state.instruct(tab, "もう一度") }
    await macs.waitUntilHeld()
    macs.sample.stopAccepting(tab)
    #expect(try state.detail(.tab(tab)).body == .content(screen, .reply(tab)))
    await macs.finish(operation, with: .noResponse)
    #expect(
      try state.detail(.tab(tab)).body == .content(screen, .status("現在、指示を受け付けていません")))
    #expect(
      state.notice
        == Notice(
          text: "「CI のエラー修正」: Mac mini に届いたかを確認できません。通信状況を確認してください。", kind: .warning))
  }

  @Test("送信中に Mac で実行中に変わったタブでは、断られた指示の失敗を知らせに出し、書いた文を残す") func failureWithoutComposer()
    async throws
  {
    state.open(.detail(docs))
    let operation = instruct()
    await macs.waitUntilHeld()
    _ = try await macs.sample.instruct(SampleData.docsTab, "Mac からの指示", attempt: UUID())
    await macs.finish(operation, with: .unavailable)
    let text = "MacBook Pro が受け付けませんでした。時間をおいて、もう一度送信してください。"
    #expect(state.notice == Notice(text: "「ドキュメント更新」: \(text)", kind: .warning))
    #expect(state[instruction: SampleData.docsTab].text == "英語版も")
    #expect(state.failure(of: .instruct(SampleData.docsTab)) == .unavailable)
  }

  @Test("入力欄のある画面では、指示の失敗を入力欄の上にだけ出す") func failureAboveComposer() async {
    state.open(.detail(docs))
    await macs.finish(instruct(), with: .unavailable)
    #expect(state.failure(of: .instruct(SampleData.docsTab)) == .unavailable)
    #expect(state.notice == nil)
  }

  @Test(
    "届いたか分からない指示は、その後にタブの状態が変わると、会話の確認を求める",
    arguments: [(.noResponse, .unconfirmed), (.unavailable, .unavailable)] as [(Failure, Failure)])
  func uncertainFailureAsksForConversation(failure: Failure, shown: Failure) async throws {
    let operation = AppState.Operation.instruct(SampleData.docsTab)
    await macs.finish(instruct(), with: failure)
    #expect(state.failure(of: operation) == failure)
    _ = try await macs.sample.instruct(SampleData.docsTab, "英語版も", attempt: UUID())
    #expect(state.failure(of: operation) == shown)
    #expect(state[instruction: SampleData.docsTab].text == "英語版も")
  }

  @Test("休眠中の会話に送った指示の応答が届かないまま実行が終わると、会話の確認を求める") func dormantInstructionFinishedWithoutResponse()
    async throws
  {
    let macs = HeldMacs(SampleData(now: Date(), including: .dormantTab))
    let state = AppState(macs: macs)
    let tab = SampleData.dormantTab
    let operation = Task { await state.instruct(tab, "続けて") }
    await macs.waitUntilHeld()
    macs.sample.openWithoutReport(tab)
    await macs.finish(operation, with: .noResponse)
    #expect(state.failure(of: .instruct(tab)) == .noResponse)
    _ = try await macs.sample.instruct(tab, "続けて", attempt: UUID())
    #expect(state.failure(of: .instruct(tab)) == .unconfirmed)
  }

  @Test(
    "送信中に問い合わせが Mac から消えても、結果が出るまで替えず、届かなければその理由を出す",
    arguments: [
      (.undelivered(.agentEnded), "エージェントが終了したため、回答を送信できませんでした。"),
      (.noResponse, "MacBook Pro に届いたかを確認できません。会話を確認してください。"),
      (.unreachable(.noAnswer), "この問い合わせは終了しています"), (nil, nil),
    ] as [(Failure?, String?)])
  func requestGoneWhileSending(failure: Failure?, text: String?) async throws {
    let subject = Subject.tab(SampleData.emitTab)
    let request = SampleData.emitRequest
    state.open(.detail(subject))
    let shown = try state.detail(subject)
    func followed() throws -> Detail.Body {
      shown.followed(by: try state.detail(subject), for: subject, in: state).body
    }
    let operation = Task { await state.choose(allow, for: request) }
    await macs.waitUntilHeld()
    macs.sample.endOnMac(request)
    #expect(try followed() == shown.body)
    await macs.finish(operation, with: failure)
    let ended = text.map {
      Detail.Body.request(request, .permission(SampleTexts.migration), ending: $0)
    }
    #expect(try followed() == ended ?? state.detail(subject).body)
  }

  @Test("動き出していない指示は、指示を受け付けるタブでは、書いた文と入力欄を残し、新しい ID で送り直せる") func notStarted() async throws {
    macs.start = .notStarted(message: nil)
    let tab = SampleData.ciTab
    let note = "前の指示は、まだ動き出していません。後から動き出すことがあるため、Mac mini で確認してから送信してください。"
    let stalled = Detail.Body.content(.screen(SampleTexts.ciScreen), .reply(tab, note: note))
    state.open(.detail(.tab(tab)))
    await macs.finish(Task { await state.instruct(tab, "もう一度") })
    #expect(state.notice == nil)
    #expect(state[instruction: tab].text == "もう一度")
    #expect(try state.detail(.tab(tab)).body == stalled)
    #expect(state.failure(of: .instruct(tab)) == nil)
    await macs.finish(Task { await state.instruct(tab) })
    #expect(Set(macs.attempts).count == 2)
    _ = try await macs.sample.instruct(tab, "もう一度", attempt: UUID())
    #expect(
      try state.detail(.tab(tab)).body
        == .content(.conversation(Conversation("もう一度")), .working))
    #expect(state.failure(of: .instruct(tab)) == .unconfirmed)
    state.open(.settings())
    #expect(state.failure(of: .instruct(tab)) == .unconfirmed)
    state[instruction: tab].text = "別の指示"
    #expect(state.failure(of: .instruct(tab)) == nil)
  }

  @Test("最初の報告が届く前のタブでも、送信中は入力欄を、動き出していなければ Mac で確認する案内を、断られたら理由を出す")
  func tabWithoutReport() async throws {
    let macs = HeldMacs(SampleData(now: Date(), including: .dormantTab))
    let state = AppState(macs: macs)
    let tab = SampleData.dormantTab
    let conversation = try state.detail(.tab(tab)).body
    state.open(.detail(.tab(tab)))
    let refused = Task { await state.instruct(tab, "続けて") }
    await macs.waitUntilHeld()
    macs.sample.openWithoutReport(tab)
    guard case .content(let content, _) = conversation else { throw NotRequest(body: conversation) }
    #expect(try state.detail(.tab(tab)).body == .content(content, .reply(tab)))
    await macs.finish(refused, with: .refused(reason: "claude が見つかりません。"))
    #expect(state.notice == Notice(text: "「起動時間の短縮」: claude が見つかりません。", kind: .warning))
    macs.start = .notStarted(message: nil)
    await macs.finish(Task { await state.start(in: workspace, agent: "claude") })
    guard case .detail(let started) = state.path.last else {
      Issue.record("始めた会話が開きません")
      return
    }
    guard case .content(_, let footer) = try state.detail(started).body else { return }
    #expect(footer == .status("まだ動き出していません。MacBook Pro で確認してください。"))
  }

  @Test("動き出していないハーネスのタブには、Mac から届いた理由を出し、休眠に戻ると、案内を消す") func notStartedWithoutScreen() async throws
  {
    let tab = SampleData.dormantTab
    var data = SampleData(now: Date(), including: .dormantTab)
    let index = try #require(data.macs[0].contents?.tabs.firstIndex { $0.id == tab.id })
    data.macs[0].contents?.tabs[index].kind = .harness
    let macs = HeldMacs(data)
    let state = AppState(macs: macs)
    let dormant = try state.detail(.tab(tab)).body
    macs.start = .notStarted(message: "フォルダーが信頼されていません。")
    await macs.finish(Task { await state.instruct(tab, "もう一度") })
    #expect(
      try state.detail(.tab(tab)).body
        == .content(
          .message("フォルダーが信頼されていません。"), .status("まだ動き出していません。MacBook Pro で確認してください。")))
    macs.sample.sleep(tab)
    #expect(try state.detail(.tab(tab)).body == dormant)
    state.open(.settings())
    macs.sample.openWithoutReport(tab)
    #expect(state.stall(of: tab) == nil)
  }

  @Test("動き出していないという結果が、動き出した後に届いたときは、送信できたものとして扱う") func notStartedAfterStarting() async throws {
    macs.start = .notStarted(message: nil)
    state.open(.detail(docs))
    let operation = instruct()
    await macs.waitUntilHeld()
    _ = try await macs.sample.instruct(SampleData.docsTab, "英語版も", attempt: UUID())
    await macs.finish(operation)
    #expect(
      try state.detail(docs).body == .content(.conversation(Conversation("英語版も")), .working))
    #expect(state[instruction: SampleData.docsTab].text.isEmpty)
    #expect(state.notice == Notice(text: "送信しました"))
  }

  @Test("画面を離れた後に、動き出していないという結果が届くと、Mac での確認を知らせで求める", arguments: [false, true])
  func notStartedAfterLeaving(isNew: Bool) async {
    macs.start = .notStarted(message: nil)
    state.open(isNew ? .newConversation(workspace) : .detail(docs))
    let operation = isNew ? start() : instruct()
    await macs.waitUntilHeld()
    state.path = []
    await macs.finish(operation)
    let name = isNew ? "orbe-core" : "ドキュメント更新"
    #expect(
      state.notice
        == Notice(text: "「\(name)」: まだ動き出していません。MacBook Pro で確認してください。", kind: .warning))
    #expect(state.path.isEmpty)
  }

  @Test("登録し直した Mac には、届いたか分からない送信を同じ ID で送り直さず、会話の確認を求める") func registrationEndsAttempts() async {
    let mac = SampleData.macBookPro
    state[opening: workspace].text = "直して"
    await macs.finish(start(), with: .noResponse)
    let registration = Registration(macID: mac, macName: "MacBook Pro", code: "")
    #expect(await state.register(registration, deviceName: "iPhone") == nil)
    #expect(state.failure(of: .start(workspace)) == .unconfirmed)
    #expect(state[opening: workspace].text == "直して")
    await macs.finish(start(), with: .noResponse)
    #expect(Set(macs.attempts).count == 2)
  }

  @Test("完了のタブは、アプリを使った後に背面へ回したときだけ既読にする") func marksReadOnlyAfterUse() async throws {
    state.open(.detail(docs))
    let opened = try state.detail(docs).header.state
    await state.suspend()
    #expect(try state.detail(docs).header.state == opened)
    state.resume()
    await state.suspend()
    #expect(try state.detail(docs).header.state == .idle)
  }

  @Test("先に回答済みだった問い合わせは、そのことを知らせ、その会話に残る") func alreadyAnswered() async {
    macs.receipt = .alreadyAnswered
    let subject = Subject.tab(SampleData.emitTab)
    state.open(.detail(subject))
    await macs.finish(Task { await state.choose(allow, for: SampleData.emitRequest) })
    #expect(state.notice == Notice(text: "すでに回答済みです"))
    #expect(state.path == [.detail(subject)])
  }

  @Test("会話の開始以外の操作を送信中の Mac は、登録を解除できない") func busyMacIsNotUnregistered() async {
    let opening = start()
    await macs.waitUntilHeld()
    #expect(state.canUnregister(SampleData.macBookPro))
    await macs.finish(opening)
    let instruction = instruct()
    await macs.waitUntilHeld()
    #expect(!state.canUnregister(SampleData.macBookPro))
    #expect(state.canUnregister(SampleData.macMini))
    await state.unregister(SampleData.macBookPro)
    #expect(state.macs.all.count == 2)
    await macs.finish(instruction)
    #expect(state.canUnregister(SampleData.macBookPro))
  }
}

extension SendingTests {
  @Test(
    "ハーネスの新規会話で接続状態が先に届いても、開始できなかった理由を表示し、読んだ完了を既読にする",
    arguments: [RemoteState.Tab.connectFailure(), .row("working", kind: "harness")])
  func harnessStartRequiresConfirmation(row: RemoteState.Tab) async throws {
    let link = FakeLink(.sample(), tabs: [row])
    let reason = "フォルダーが信頼されていません。"
    link.started = .init(outcome: .notStarted, tabId: row.tabId, message: reason)
    link.conversations = [.success(.init(prompt: nil, response: nil))]
    let macs = try RemoteMacs.connected(to: link)
    let state = AppState(macs: macs)
    let workspace = WorkspaceRef(mac: link.mac.id, id: row.workspaceId)
    let tab = TabRef(mac: link.mac.id, id: row.tabId)
    state.open(.newConversation(workspace))
    state[opening: workspace].text = "修正してください"
    await state.start(in: workspace, agent: "harness")
    #expect(state.path == [.detail(.tab(tab))])
    #expect(state.notice == nil)
    let detail = try state.detail(.tab(tab))
    #expect(
      detail.body == .content(.message(reason), .status("まだ動き出していません。MacBook Pro で確認してください。")))
    guard row.agentState == "done" else { return }
    #expect(detail.sources == [.conversation(tab)])
    for source in detail.sources { await macs.read(source) }
    state.path = []
    await wait { link.marks.count == 1 }
    #expect(
      link.marks == [
        MarkReadRequest(tabId: tab.id, stateChangedAt: try #require(row.stateChangedAt))
      ])
  }

  @Test("端末の新規会話では開始結果に先行する実行中と完了を送信成功と判定する", arguments: ["working", "done"])
  func terminalStartedBeforeReply(report: String) async throws {
    let row = RemoteState.Tab.row(report)
    let link = FakeLink(.sample(), tabs: [row])
    link.started = .init(outcome: .notStarted, tabId: row.tabId)
    let state = AppState(macs: try RemoteMacs.connected(to: link))
    let workspace = WorkspaceRef(mac: link.mac.id, id: row.workspaceId)
    state.open(.newConversation(workspace))
    state[opening: workspace].text = "修正してください"
    await state.start(in: workspace, agent: "claude")
    #expect(state.notice == Notice(text: "送信しました"))
    #expect(state.stall(of: TabRef(mac: link.mac.id, id: row.tabId)) == nil)
  }

  @Test("始めた会話が後から動き出すと、次に書く指示には、届いたかの確認を求めない") func nextInstructionAfterLateStart() async throws {
    macs.start = .notStarted(message: nil)
    state.open(.newConversation(workspace))
    state[opening: workspace].text = "直して"
    await macs.finish(Task { await state.start(in: workspace, agent: "claude") })
    guard case .detail(.tab(let tab)) = state.path.last else {
      Issue.record("始めた会話が開きません")
      return
    }
    #expect(state.stall(of: tab) != nil)
    _ = try await macs.sample.instruct(tab, "直して", attempt: UUID())
    state[instruction: tab].text = "次の指示"
    #expect(state.stall(of: tab) == nil)
    #expect(state.failure(of: .instruct(tab)) == nil)
  }
}
