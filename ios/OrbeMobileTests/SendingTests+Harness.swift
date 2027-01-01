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
  private var reason: String { "フォルダーが信頼されていません。" }
  private var confirmation: Detail.Body {
    .content(.message(reason), .status("まだ動き出していません。MacBook Pro で確認してください。"))
  }

  private func startHarness(
    with row: RemoteState.Tab, failedAt: RemoteTimestamp?
  ) async -> TabRef {
    link.replace([row])
    link.started = .init(
      outcome: .notStarted, tabId: row.tabId, message: reason, stateChangedAt: failedAt)
    link.conversations = [.success(.init(prompt: nil, response: nil))]
    let workspace = WorkspaceRef(mac: link.mac.id, id: row.workspaceId)
    let tab = TabRef(mac: link.mac.id, id: row.tabId)
    state.resume()
    state.open(.newConversation(workspace))
    state[opening: workspace].text = "修正してください"
    await state.start(in: workspace, agent: "harness")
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
    #expect(initial.body == confirmation)
    if row.agentState == "working" {
      #expect(initial.sources.isEmpty)
      link.replace([failure])
    }
    let detail = try state.detail(.tab(tab))
    #expect(detail.body == confirmation)
    #expect(detail.sources == [.conversation(tab)])
    for source in detail.sources { await macs.read(source) }
    #expect(try state.detail(.tab(tab)).body == confirmation)
    state.path = []
    await state.suspend()
    #expect(link.marks == [MarkReadRequest(tabId: tab.id, stateChangedAt: at)])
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

  @Test(
    "別の接続試行や受付可、ジョブ使用中、休眠への遷移で信頼確認の理由を消す",
    arguments: [
      RemoteState.Tab.row("working", at: 6, kind: "harness"), .connectFailure(at: 6),
      .row("done", at: 5, kind: "harness", acceptsInstruction: true),
      .connectFailure(heldByJob: true), .row(nil, kind: "harness", isDormant: true),
    ])
  func clearsHarnessConfirmation(next: RemoteState.Tab) async throws {
    let failure = RemoteState.Tab.connectFailure()
    let tab = await startHarness(with: failure, failedAt: failure.stateChangedAt)
    #expect(try state.detail(.tab(tab)).body == confirmation)
    link.replace([next])
    let detail = try state.detail(.tab(tab))
    guard case .content(.loading, _) = detail.body else {
      Issue.record("現在の会話の読み込みが始まりません")
      return
    }
    if next == .connectFailure(at: 6) {
      for source in detail.sources { await macs.read(source) }
      #expect(
        try state.detail(.tab(tab)).body
          == .content(
            .conversation(Conversation(message: "接続に失敗しました")), .status("現在、指示を受け付けていません")))
    }
  }
}
