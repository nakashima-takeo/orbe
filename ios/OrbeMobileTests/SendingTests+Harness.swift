import Foundation
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

extension SendingTests {
  @MainActor struct Harness {
    let link: FakeLink
    let macs: RemoteMacs
    let state: AppState

    init() throws {
      link = FakeLink(.sample())
      macs = try .connected(to: link)
      state = AppState(macs: macs)
    }
  }
}

extension SendingTests.Harness {
  private var reason: String { "信頼していないリポジトリです: ~/dev/orbe。設定の「リポジトリの信頼」で信頼できます。" }
  private var unavailableFooter: Detail.Footer { .status("現在、指示を受け付けていません") }
  private var failedBody: Detail.Body {
    .content(.conversation(Conversation(message: "接続に失敗しました")), unavailableFooter)
  }

  private func confirmation(_ start: StartRef? = nil) -> Detail.Body {
    .content(
      .message(reason, heading: nil),
      .status("まだ動き出していません。MacBook Pro で確認してください。", dismissing: start))
  }
  private func startResult(_ start: StartRef? = nil) -> Detail.Body {
    .content(
      .message(reason, heading: "会話の開始時の結果"),
      .status("MacBook Pro で確認してください。", dismissing: start))
  }
  private func retryFooter(for retry: RemoteState.Tab) -> Detail.Footer {
    retry.agentState == "working" ? .working : unavailableFooter
  }

  private func startHarness(with row: RemoteState.Tab, failedAt: RemoteTimestamp?) async -> TabRef {
    link.replace([row])
    link.started = .success(
      .init(outcome: .notStarted, tabId: row.tabId, message: reason, stateChangedAt: failedAt))
    link.conversations = [.success(.init(prompt: nil, response: nil))]
    let workspace = WorkspaceRef(mac: link.mac.id, id: row.workspaceId)
    let tab = TabRef(mac: link.mac.id, id: row.tabId)
    state.resume()
    state.open(.newConversation(workspace))
    state[opening: .new(in: workspace)].text = "修正してください"
    await state.start(.new(in: workspace), at: .folder, agent: "harness")
    #expect(state.path == [.detail(.tab(tab))])
    #expect(state.notice == nil)
    return tab
  }

  @Test(
    "信頼確認の理由は完了の受信順にかかわらず表示し、画面を離れると読んだ完了だけを既読にする",
    arguments: [
      RemoteState.Tab.connectFailure(), .row("working", kind: "harness"),
      .row("working", at: 5, kind: "harness"),
    ], [true, false])
  func harnessStartRequiresConfirmation(row: RemoteState.Tab, hasTime: Bool) async throws {
    let failure = RemoteState.Tab.connectFailure()
    let at = try #require(failure.stateChangedAt)
    let tab = await startHarness(with: row, failedAt: hasTime ? at : nil)
    let initial = try state.detail(.tab(tab))
    #expect(initial.body == confirmation())
    if row.agentState == "working" {
      #expect(initial.sources.isEmpty)
      link.replace([failure])
    }
    let detail = try state.detail(.tab(tab))
    #expect(detail.body == confirmation())
    #expect(detail.sources == [.conversation(tab)])
    for source in detail.sources { await macs.read(source) }
    #expect(try state.detail(.tab(tab)).body == confirmation())
    state.path = []
    await state.suspend()
    #expect(link.marks == [MarkReadRequest(tabId: tab.id, stateChangedAt: at)])
  }

  @Test(
    "信頼確認の状態が消えたとき、接続中の既読では理由と案内を保ち、再接続後は切断中の画面更新にかかわらず開始時の結果として示す",
    arguments: [(false, false), (true, false), (true, true)])
  func keepsConfirmationAfterClearing(reconnects: Bool, showsWhileDisconnected: Bool) async throws {
    let failure = RemoteState.Tab.connectFailure()
    let at = try #require(failure.stateChangedAt)
    let tab = await startHarness(with: .row("working", kind: "harness"), failedAt: at)
    #expect(state.show()?.body == confirmation())
    link.replace([failure])
    let done = try #require(state.show())
    #expect(done.body == confirmation())
    for source in done.sources { await macs.read(source) }
    if reconnects {
      await state.suspend()
      #expect(link.marks == [MarkReadRequest(tabId: tab.id, stateChangedAt: at)])
      link.status = .connecting
      state.resume()
      if showsWhileDisconnected { #expect(state.show()?.body == confirmation()) }
    }
    link.replace([.row(nil, kind: "harness")])
    link.status = .connected
    let expected = reconnects ? startResult() : confirmation()
    let resumed = try #require(state.show())
    #expect(resumed.body == expected)
    #expect(resumed.header.state == nil)
    #expect(resumed.sources == [.conversation(tab)])
    for source in resumed.sources { await macs.read(source) }
    #expect(state.show()?.body == expected)
    state.path = []
    state.open(.detail(.tab(tab)))
    let reading = Task { await macs.keepReading(.conversation(tab)) }
    await wait { macs.conversation(of: tab) == .loaded(Conversation(isAwaitingResponse: true)) }
    reading.cancel()
    await reading.value
    #expect(state.show()?.body == .content(.message("会話の記録がありません。"), unavailableFooter))
  }

  @Test("再接続時に同じ試行を確認できた場合は、既読後も信頼確認の理由と案内を保つ", arguments: [false, true])
  func confirmsSameAttemptOnReconnect(showsWhileDisconnected: Bool) async {
    let failure = RemoteState.Tab.connectFailure()
    _ = await startHarness(with: failure, failedAt: failure.stateChangedAt)
    #expect(state.show()?.body == confirmation())
    link.status = .unreachable(.noResponse)
    if showsWhileDisconnected { #expect(state.show()?.body == confirmation()) }
    link.status = .connected
    #expect(state.show()?.body == confirmation())
    link.replace([.row(nil, kind: "harness")])
    #expect(state.show()?.body == confirmation())
  }

  @Test("時刻のない開始結果は実行中の状態が消えても保持し、再試行後は引き継がない")
  func keepsUntimedConfirmationUntilRetry() async throws {
    let tab = await startHarness(with: .row("working", kind: "harness"), failedAt: nil)
    #expect(state.show()?.body == confirmation())
    let cleared = RemoteState.Tab.row(nil, kind: "harness")
    link.replace([cleared])
    let detail = try #require(state.show())
    #expect(detail.body == confirmation())
    #expect(detail.header.state == nil)
    #expect(detail.sources == [.conversation(tab)])
    link.replace([.row("working", at: 6, kind: "harness")])
    #expect(state.show()?.body == .content(.loading, .working))
    link.replace([cleared])
    #expect(state.show()?.body == .content(.loading, unavailableFooter))
  }

  @Test(
    "状態が消えた後に届いた理由は会話の開始時の結果として示し、再試行や開き直しで消す",
    arguments: [true, false],
    [nil, .row("working", at: 6, kind: "harness"), .connectFailure(at: 6)] as [RemoteState.Tab?])
  func unverifiedHarnessStart(hasTime: Bool, retry: RemoteState.Tab?) async {
    let at = RemoteState.Tab.connectFailure().stateChangedAt
    let cleared = RemoteState.Tab.row(nil, kind: "harness")
    let tab = await startHarness(with: cleared, failedAt: hasTime ? at : nil)
    #expect(state.show()?.body == startResult())
    if let retry {
      link.replace([retry])
      #expect(state.show()?.body == .content(.loading, retryFooter(for: retry)))
      link.replace([cleared])
    } else {
      state.path = []
      state.open(.detail(.tab(tab)))
    }
    #expect(state.show()?.body == .content(.loading, unavailableFooter))
  }

  @Test(
    "Mac での再試行後に初回の開始結果が届くと、開始画面では現在の会話を開き、画面を離れていれば対象を示して確認を促す",
    arguments: [RemoteState.Tab.row("working", at: 6, kind: "harness"), .connectFailure(at: 6)],
    [false, true])
  func startResultAfterRetry(retry: RemoteState.Tab, leaves: Bool) async {
    let failure = RemoteState.Tab.connectFailure()
    let workspace = WorkspaceRef(mac: link.mac.id, id: failure.workspaceId)
    let tab = TabRef(mac: link.mac.id, id: failure.tabId)
    link.isSilent = true
    link.started = .success(
      .init(
        outcome: .notStarted, tabId: tab.id, message: reason,
        stateChangedAt: failure.stateChangedAt))
    state.resume()
    state.openNewConversation(in: workspace)
    state[opening: .new(in: workspace)].text = "修正してください"
    let start = Task { await state.start(.new(in: workspace), at: .folder, agent: "harness") }
    await wait { link.unanswered == 1 }
    if leaves { state.path = [] }
    link.replace([retry])
    link.isSilent = false
    await start.value
    #expect(state.stall(of: tab) == nil)
    if leaves {
      #expect(state.path.isEmpty)
      #expect(state.notice == Notice(text: "「orbe-core」: MacBook Pro で確認してください。", kind: .warning))
    } else {
      #expect(state.path == [.detail(.tab(tab))])
      #expect(state.notice == nil)
      #expect(state.show()?.body == .content(.loading, retryFooter(for: retry)))
    }
  }

  @Test("開始結果の再取得時に再送後の回答があれば、回答を表示した場合だけ既読にする", arguments: [false, true])
  func retriedHarnessReply(isShown: Bool) async throws {
    let row = RemoteState.Tab.row("done", at: 6, kind: "harness", acceptsInstruction: true)
    let tab = await startHarness(
      with: row, failedAt: RemoteState.Tab.connectFailure().stateChangedAt)
    let detail = try state.detail(.tab(tab))
    #expect(detail.body == .content(.loading, .reply(tab)))
    if isShown {
      link.conversations = [
        .success(
          .init(
            prompt: .init(text: "再送", truncated: false),
            response: .init(text: "回答", truncated: false, answersPrompt: true)))
      ]
      for source in detail.sources { await macs.read(source) }
      #expect(
        try state.detail(.tab(tab)).body
          == .content(.conversation(Conversation("再送", response: "回答")), .reply(tab)))
    }
    state.path = []
    await state.suspend()
    let read = MarkReadRequest(tabId: tab.id, stateChangedAt: try #require(row.stateChangedAt))
    #expect(link.marks == (isShown ? [read] : []))
  }

  private func expectLoading(_ detail: Detail) {
    if case .content(.loading, _) = detail.body { return }
    Issue.record("現在の会話の読み込みが始まりません")
  }

  @Test(
    "別の接続試行や受付可、ジョブ使用中、休眠への遷移で信頼確認の理由を消す",
    arguments: [
      RemoteState.Tab.row("working", at: 6, kind: "harness"), .connectFailure(at: 6),
      .row("waiting", at: 6, kind: "harness"),
      .row("idle", at: 6, kind: "harness", acceptsInstruction: false),
      .row("done", at: 5, kind: "harness", acceptsInstruction: true),
      .row(nil, kind: "harness", acceptsInstruction: true),
      .row("working", at: 5, kind: "harness", heldByJob: true),
      .row(nil, kind: "harness", isDormant: true, acceptsInstruction: false),
    ], [true, false])
  func clearsHarnessConfirmation(next: RemoteState.Tab, hasTime: Bool) async throws {
    let failure = RemoteState.Tab.connectFailure()
    let tab = await startHarness(with: failure, failedAt: hasTime ? failure.stateChangedAt : nil)
    #expect(state.show()?.body == confirmation())
    link.replace([next])
    let detail = try #require(state.show())
    expectLoading(detail)
    if next == .connectFailure(at: 6) {
      for source in detail.sources { await macs.read(source) }
      #expect(state.show()?.body == failedBody)
    }
    link.replace([.row(nil, kind: "harness")])
    #expect(state.show()?.body == (try state.detail(.tab(tab))).body)
  }

  private struct ListedStart {
    let ref: StartRef
    let tab: TabRef
    let row: RemoteState.Start
    let at: RemoteTimestamp
    var subject: Subject { .start(ref) }
    var cleared: RemoteState.Tab { with(.row(nil, kind: "harness")) }
    func with(_ base: RemoteState.Tab) -> RemoteState.Tab {
      var copy = base
      copy.startId = ref.id
      return copy
    }
  }

  private func setupListedStart() throws -> ListedStart {
    let ref = StartRef(mac: link.mac.id, id: UUID())
    var failure = RemoteState.Tab.connectFailure()
    failure.startId = ref.id
    let at = try #require(failure.stateChangedAt)
    let row = RemoteState.Start(
      startId: ref.id, workspaceId: failure.workspaceId, agent: "harness", state: "not_started",
      startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)), promptExcerpt: "修正してください",
      message: reason, stateChangedAt: at)
    link.conversations = [.success(.init(prompt: nil, response: nil))]
    link.replace([failure], starts: [row])
    state.resume()
    return ListedStart(
      ref: ref, tab: TabRef(mac: link.mac.id, id: failure.tabId), row: row, at: at)
  }

  private func replaceAndRead(_ tabs: [RemoteState.Tab], starts: [RemoteState.Start]) async {
    let before = link.reads
    link.replace(tabs, starts: starts)
    await wait { link.reads > before }
  }

  @Test(
    "一覧の開始行経由でハーネスの信頼確認に止まった場合は、完了時刻を照合して理由と案内を示し、既読・再接続・案内を閉じる・別試行に応じる",
    arguments: [false, true])
  func listedHarnessStartTrustConfirmation(reconnects: Bool) async throws {
    let listed = try setupListedStart()
    #expect(state.sections.flatMap(\.rows).first { $0.id == listed.subject }?.mark == .warning)
    state.open(.detail(listed.subject))
    let done = try #require(state.show())
    #expect(done.body == confirmation(listed.ref))
    #expect(done.sources == [.conversation(listed.tab)])
    await macs.read(.conversation(listed.tab))
    if reconnects {
      await state.suspend()
      #expect(link.marks == [MarkReadRequest(tabId: listed.tab.id, stateChangedAt: listed.at)])
      state.resume()
    }
    link.replace([listed.cleared], starts: [listed.row])
    link.status = .connected
    let afterClear = try #require(state.show())
    #expect(afterClear.body == (reconnects ? startResult(listed.ref) : confirmation(listed.ref)))
    #expect(afterClear.sources == [.conversation(listed.tab)])
    if !reconnects {
      await macs.read(.conversation(listed.tab))
      link.replace([listed.cleared], starts: [])
      #expect(state.show()?.body == failedBody)
      link.replace([listed.cleared], starts: [listed.row])
    }
    state.path = []
    state.open(.detail(listed.subject))
    #expect(state.show()?.body == startResult(listed.ref))
    let reading = Task { await macs.keepReading(.conversation(listed.tab)) }
    await wait {
      macs.conversation(of: listed.tab) == .loaded(Conversation(isAwaitingResponse: true))
    }
    await replaceAndRead([listed.with(.connectFailure(at: 6))], starts: [listed.row])
    #expect(state.show()?.body == failedBody)
    await replaceAndRead([listed.cleared], starts: [])
    #expect(state.show()?.body == failedBody)
    reading.cancel()
    await reading.value
  }

  @Test(
    "一覧の開始行経由でも、別の状態や受付可、ジョブ使用中、休眠への遷移で一覧の警告印と詳細の信頼確認を解除する",
    arguments: [
      RemoteState.Tab.row("working", at: 6, kind: "harness"), .connectFailure(at: 6),
      .row("waiting", at: 6, kind: "harness"),
      .row("idle", at: 6, kind: "harness", acceptsInstruction: false),
      .row("done", at: 5, kind: "harness", acceptsInstruction: true),
      .row(nil, kind: "harness", acceptsInstruction: true),
      .row("done", at: 5, kind: "harness", heldByJob: true, acceptsInstruction: false),
      .row(nil, kind: "harness", isDormant: true, acceptsInstruction: false),
    ])
  func clearsListedHarnessStartConfirmation(next: RemoteState.Tab) throws {
    let listed = try setupListedStart()
    #expect(state.sections.flatMap(\.rows).first { $0.id == listed.subject }?.mark == .warning)
    state.open(.detail(listed.subject))
    #expect(state.show()?.body == confirmation(listed.ref))
    link.replace([listed.with(next)], starts: [listed.row])
    let row = try #require(state.sections.flatMap(\.rows).first { $0.id == listed.subject })
    #expect(row.mark != .warning)
    expectLoading(try #require(state.show()))
  }

  enum ListedStartEntry: CaseIterable { case confirmation, startResult, retry }

  @Test(
    "開始行が残るハーネスタブで詳細画面が別試行を表示した後は、状態が消えても初回信頼確認へ巻き戻らない",
    arguments: [RemoteState.Tab.row("working", at: 6, kind: "harness"), .connectFailure(at: 6)],
    ListedStartEntry.allCases)
  func doesNotRevertToListedHarnessStartAfterRetry(
    retry: RemoteState.Tab, entry: ListedStartEntry
  ) async throws {
    let listed = try setupListedStart()
    let retryRow = listed.with(retry)
    let initial: Detail.Body
    switch entry {
    case .confirmation: initial = confirmation(listed.ref)
    case .startResult:
      link.replace([listed.cleared], starts: [listed.row])
      initial = startResult(listed.ref)
    case .retry:
      link.replace([retryRow], starts: [listed.row])
      initial = .content(.loading, retryFooter(for: retry))
    }
    state.open(.detail(listed.subject))
    #expect(state.show()?.body == initial)
    let reading = Task { await macs.keepReading(.conversation(listed.tab)) }
    await wait { macs.conversation(of: listed.tab) != .loading }
    let content: Detail.Content =
      retry.agentState == "working"
      ? .message("会話の記録がありません。") : .conversation(Conversation(message: "接続に失敗しました"))
    if entry != .retry { await replaceAndRead([retryRow], starts: [listed.row]) }
    #expect(state.show()?.body == .content(content, retryFooter(for: retry)))
    await replaceAndRead([listed.cleared], starts: [listed.row])
    #expect(state.show()?.body == .content(content, unavailableFooter))
    link.replace([listed.cleared, .row("working", at: 7, id: 2)], starts: [listed.row])
    #expect(state.show()?.body == .content(content, unavailableFooter))
    reading.cancel()
    await reading.value
    state.path = []
    state.open(.detail(listed.subject))
    #expect(state.show()?.body == startResult(listed.ref))
  }
}
