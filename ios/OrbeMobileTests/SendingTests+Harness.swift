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
  var reason: String { "信頼していないリポジトリです: ~/dev/orbe。設定の「リポジトリの信頼」で信頼できます。" }
  var unavailableFooter: Detail.Footer { .status("現在、指示を受け付けていません") }
  var failedBody: Detail.Body {
    .content(.conversation(Conversation(message: "接続に失敗しました")), unavailableFooter)
  }

  func confirmation(_ start: StartRef? = nil) -> Detail.Body {
    .content(
      .message(reason, heading: nil),
      .status("まだ動き出していません。MacBook Pro で確認してください。", dismissing: start))
  }
  func startResult(_ start: StartRef? = nil) -> Detail.Body {
    .content(
      .message(reason, heading: "会話の開始時の結果"),
      .status("MacBook Pro で確認してください。", dismissing: start))
  }
  func retryFooter(for retry: RemoteState.Tab) -> Detail.Footer {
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

  func expectLoading(_ detail: Detail) {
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

  @Test(
    "未読のハーネス信頼確認タブを一覧から開き直しても理由と案内を保つ",
    arguments: [
      RemoteState.Tab.connectFailure(), .row("working", at: 4, kind: "harness"),
    ])
  func keepsHarnessTrustConfirmationWhenReopeningUnreadTab(row: RemoteState.Tab) async throws {
    let at = try #require(RemoteState.Tab.connectFailure().stateChangedAt)
    let tab = await startHarness(with: row, failedAt: at)
    #expect(state.show()?.body == confirmation())
    state.path = []
    state.open(.detail(.tab(tab)))
    #expect(state.show()?.body == confirmation())
  }

  @Test(
    "未確認で受けたハーネス信頼確認に一致する状態が後から届くと通常表示へ昇格し、既読保持とバナー抑止が機能する",
    arguments: [
      RemoteState.Tab.connectFailure(at: 5), .row("working", at: 4, kind: "harness"),
    ])
  func promotesUnverifiedHarnessStallWhenMatchingActivityArrives(
    arrived: RemoteState.Tab
  ) async throws {
    let failure = RemoteState.Tab.connectFailure(at: 5)
    let at = try #require(failure.stateChangedAt)
    let cleared = RemoteState.Tab.row(nil, kind: "harness")
    let tab = await startHarness(with: cleared, failedAt: at)
    #expect(state.show()?.body == startResult())

    link.replace([arrived])
    #expect(state.show()?.body == confirmation())
    if arrived.agentState == "working" {
      link.replace([failure])
      #expect(state.show()?.body == confirmation())
    }

    let sameFailure = PushTarget(
      mac: link.mac.id, event: .done(tab.id, at: Date(timeIntervalSince1970: 5)))
    #expect(state.presentationOptions(for: sameFailure) == [.list, .sound])

    link.replace([cleared])
    let afterClear = try #require(state.show())
    #expect(afterClear.body == confirmation())
    #expect(afterClear.sources == [.conversation(tab)])
    #expect(state.stall(of: tab) == nil)

    state.path = []
    state.open(.detail(.tab(tab)))
    #expect(state.show()?.body == .content(.loading, unavailableFooter))
  }
}
