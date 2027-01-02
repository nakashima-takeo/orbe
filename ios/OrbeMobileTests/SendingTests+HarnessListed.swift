import Foundation
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

extension SendingTests.Harness {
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
    let reopened = try #require(state.show())
    #expect(reopened.body == startResult(listed.ref))
    #expect(reopened.sources.isEmpty)
    link.replace([listed.cleared], starts: [])
    #expect(state.show()?.sources == [.conversation(listed.tab)])
    let reading = Task { await macs.keepReading(.conversation(listed.tab)) }
    await wait {
      macs.conversation(of: listed.tab) == .loaded(Conversation(isAwaitingResponse: true))
    }
    #expect(state.show()?.body == .content(.message("会話の記録がありません。"), unavailableFooter))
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
      await macs.read(.conversation(listed.tab))
      link.replace([listed.cleared], starts: [listed.row])
      await macs.read(.conversation(listed.tab))
      initial = startResult(listed.ref)
    case .retry:
      link.replace([retryRow], starts: [listed.row])
      initial = .content(.loading, retryFooter(for: retry))
    }
    state.open(.detail(listed.subject))
    let opened = try #require(state.show())
    #expect(opened.body == initial)
    #expect(opened.sources == (entry == .startResult ? [] : [.conversation(listed.tab)]))
    let reading: Task<Void, Never>
    if entry == .startResult {
      link.replace([retryRow], starts: [listed.row])
      #expect(state.show()?.sources == [.conversation(listed.tab)])
      let reads = link.reads
      let expected =
        retry.agentState == "working"
        ? Conversation(isAwaitingResponse: true) : Conversation(message: "接続に失敗しました")
      reading = Task { await macs.keepReading(.conversation(listed.tab)) }
      await wait { link.reads > reads && macs.conversation(of: listed.tab) == .loaded(expected) }
    } else {
      reading = Task { await macs.keepReading(.conversation(listed.tab)) }
      await wait { macs.conversation(of: listed.tab) != .loading }
      if entry == .confirmation { await replaceAndRead([retryRow], starts: [listed.row]) }
    }
    let content: Detail.Content =
      retry.agentState == "working"
      ? .message("会話の記録がありません。") : .conversation(Conversation(message: "接続に失敗しました"))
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

  @Test(
    "開始行が残るハーネスタブで問い合わせを表示した後は、解消後に状態が消えても初回開始時の案内へ戻さない",
    arguments: [false, true], [false, true])
  func doesNotRevertToListedHarnessStartAfterRequest(
    isAnswerable: Bool, fromConfirmation: Bool
  ) async throws {
    let listed = try setupListedStart()
    if fromConfirmation {
      state.open(.detail(listed.subject))
      #expect(state.show()?.body == confirmation(listed.ref))
    }
    let requestRef = RequestRef(mac: link.mac.id, id: "r-1")
    link.state = RemoteState(
      workspaces: [.sample], tabs: [listed.cleared],
      requests: [.permission(requestRef.id, tab: listed.tab.id, answerable: isAnswerable)],
      starts: [listed.row])

    if !fromConfirmation { state.open(.detail(listed.subject)) }
    let duringRequest = try #require(state.show())
    #expect(duringRequest.header.state == .waiting)
    let expectedFooter: Detail.Footer? =
      isAnswerable ? nil : .answerOnMac("MacBook Pro で回答してください")
    #expect(duringRequest.body == .content(.loading, expectedFooter))
    #expect(
      duringRequest.sources == [isAnswerable ? .request(requestRef) : .conversation(listed.tab)])

    link.state = RemoteState(
      workspaces: [.sample], tabs: [listed.cleared], requests: [], starts: [listed.row])
    let afterClear = try #require(state.show())
    #expect(afterClear.body == .content(.loading, unavailableFooter))
    await macs.read(.conversation(listed.tab))
    #expect(state.show()?.body == .content(.message("会話の記録がありません。"), unavailableFooter))

    state.path = []
    state.open(.detail(listed.subject))
    let reopened = try #require(state.show())
    #expect(reopened.body == startResult(listed.ref))
    #expect(reopened.sources.isEmpty)
  }
}
