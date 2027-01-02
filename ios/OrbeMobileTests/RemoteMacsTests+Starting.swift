import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

extension RemoteMacsTests {
  private func start(
    _ attempt: UUID, on macs: RemoteMacs
  ) -> Task<Result<StartResult, Failure>, Never> {
    Task {
      do throws(Failure) {
        return .success(
          try await macs.start(
            in: WorkspaceRef(mac: mac.id, id: RemoteState.Workspace.sample.id), from: "new",
            agent: "claude", prompt: "直して", attempt: attempt))
      } catch { return .failure(error) }
    }
  }

  private func waitForReply(of link: FakeLink) async {
    await wait { link.starts.count == 1 && link.unanswered == 0 }
    for _ in 0..<20 { await Task.yield() }
  }

  private func opened(_ attempt: UUID) -> RemoteState.Tab {
    var tab = RemoteState.Tab.row(nil)
    tab.startId = attempt
    return tab
  }

  @Test("開始の ID が、行かタブとして一覧に届くと、応答を待たずに、受け取られたものとして扱う", arguments: [false, true])
  func receivedOnceListed(isTab: Bool) async throws {
    let link = FakeLink(mac)
    link.isSilent = true
    let attempt = UUID()
    let started = start(attempt, on: try makeMacs(link))
    await wait { link.unanswered == 1 }
    link.replace(isTab ? [opened(attempt)] : [], starts: isTab ? [] : [.row(attempt, "starting")])
    #expect(await started.value == .success(.received))
    await wait { link.unanswered == 0 }
  }

  @Test("応答が一覧より先に届くと、開いたタブが一覧に届くまで、結果を決めない") func waitsForTab() async throws {
    let link = FakeLink(mac)
    let attempt = UUID()
    let started = start(attempt, on: try makeMacs(link))
    await waitForReply(of: link)
    link.replace([opened(attempt)])
    #expect(await started.value == .success(.received))
  }

  @Test(
    "行が一覧にある開始は、始められなかったと応答が返っても、受け取られたものとして扱い、失敗は行に示させる",
    arguments: [StartConversationReply.Outcome.failed, .unknown, .notStarted])
  func leavesFailureToRow(outcome: StartConversationReply.Outcome) async throws {
    let link = FakeLink(mac)
    let attempt = UUID()
    let tab = outcome == .notStarted ? 1 : nil
    link.started = .success(StartConversationReply(outcome: outcome, tabId: tab, message: "理由"))
    link.replace(tab == nil ? [] : [opened(attempt)], starts: [.row(attempt, outcome.rawValue)])
    #expect(await start(attempt, on: try makeMacs(link)).value == .success(.received))
  }

  @Test(
    "応答の前に接続が切れると、つなぎ直した最初の一覧を受け取るまで結果を決めず、ID が無ければ、もう一度送信するように求める",
    arguments: [(true, .success(.received)), (false, .failure(.unlisted))]
      as [(Bool, Result<StartResult, Failure>)])
  func decidesAfterReconnecting(isListed: Bool, result: Result<StartResult, Failure>) async throws {
    let link = FakeLink(mac)
    link.status = .unreachable(.noResponse)
    link.started = .failure(.unreachable(.noResponse, wasSent: true))
    let attempt = UUID()
    let macs = try makeMacs(link)
    let started = start(attempt, on: macs)
    await waitForReply(of: link)
    if isListed { link.replace([], starts: [.row(attempt, "failed")]) }
    link.status = .connected
    #expect(await started.value == result)
  }

  @Test(
    "応答の前に接続が替わると、新しい接続の一覧を受け取るまで結果を決めない。ID が無ければ、接続方法だけを変えた Mac には、もう一度送信するように、登録し直した Mac には、会話を確認するように求める",
    arguments: [true, false], [true, false])
  func replacedWhileUncertain(isListed: Bool, keepsRegistration: Bool) async throws {
    let old = FakeLink(mac)
    old.isSilent = true
    let new = FakeLink(keepsRegistration ? mac : mac.registeredAgain)
    new.status = .connecting
    let macs = try makeMacs(old, registering: FakeRegistration(.success(new)))
    macs.resume()
    let attempt = UUID()
    let started = start(attempt, on: macs)
    await wait { old.unanswered == 1 }
    #expect(try await register(mac, in: macs) == nil)
    await wait { old.unanswered == 0 }
    if isListed { new.replace([], starts: [.row(attempt, "starting")]) }
    new.status = .connected
    let unlisted = keepsRegistration ? Failure.unlisted : .unconfirmed
    #expect(await started.value == (isListed ? .success(.received) : .failure(unlisted)))
  }

  @Test("応答が無く、つなぎ直すのを待っている間に接続が替わっても、新しい接続の一覧を受け取るまで結果を決めない")
  func replacedWhileReconnecting() async throws {
    let old = FakeLink(mac)
    old.status = .unreachable(.noResponse)
    old.started = .failure(.unreachable(.noResponse, wasSent: true))
    let new = FakeLink(mac)
    new.status = .connecting
    let macs = try makeMacs(old, registering: FakeRegistration(.success(new)))
    macs.resume()
    let attempt = UUID()
    let started = start(attempt, on: macs)
    await waitForReply(of: old)
    #expect(try await register(mac, in: macs) == nil)
    for _ in 0..<20 { await Task.yield() }
    new.replace([], starts: [.row(attempt, "starting")])
    new.status = .connected
    #expect(await started.value == .success(.received))
  }

  @Test(
    "中断したと応答が返ったときだけ、中断できたものとして扱う",
    arguments: [(.cancelled, .cancelled), (.unknown, .notCancelled)]
      as [(CancelStartReply.Outcome, CancelResult)])
  func cancels(outcome: CancelStartReply.Outcome, result: CancelResult) async throws {
    let link = FakeLink(mac)
    link.cancelled = outcome
    let start = StartRef(mac: mac.id, id: UUID())
    #expect(try await makeMacs(link).cancel(start) == result)
    #expect(link.cancels.map(\.startId) == [start.id])
  }

  @Test("始まったことを確かめられない状態になると、タブの状態が変わらなくても、端末の文字を読み直す") func rereadsScreenOfStalledStart()
    async throws
  {
    let attempt = UUID()
    let link = FakeLink(mac)
    link.replace([opened(attempt)], starts: [.row(attempt, "starting")])
    link.screens = ["起動中", "信頼しますか"]
    let macs = try makeMacs(link)
    let reading = Task { await macs.keepReading(.screen(tab)) }
    await wait { macs.screen(of: tab) == .loaded("起動中") }
    link.replace([opened(attempt)], starts: [.row(attempt, "not_started")])
    await wait { macs.screen(of: tab) == .loaded("信頼しますか") }
    reading.cancel()
    await reading.value
  }

  @Test("送信した文と候補は、始まらなかったことが分かってから読む") func readsContentOnceEnded() async throws {
    let start = StartRef(mac: mac.id, id: UUID())
    let link = FakeLink(mac)
    link.replace([], starts: [.row(start.id, "starting")])
    let macs = try makeMacs(link)
    await macs.read(.start(start))
    #expect(macs.content(of: start) == .loading)
    link.replace([], starts: [.row(start.id, "failed")])
    await macs.read(.start(start))
    #expect(macs.content(of: start) == .loaded(.init(prompt: "直して", source: "issue:7")))
  }
}
