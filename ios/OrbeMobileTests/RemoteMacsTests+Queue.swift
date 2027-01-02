import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

extension RemoteMacsTests {
  private func queue(
    _ attempt: UUID, on macs: RemoteMacs
  ) -> Task<Result<QueueResult, Failure>, Never> {
    Task {
      do throws(Failure) {
        return .success(try await macs.queue("続けて", in: tab, attempt: attempt))
      } catch { return .failure(error) }
    }
  }

  private func cancel(
    _ id: UUID, on macs: RemoteMacs
  ) -> Task<Result<QueueCancelResult, Failure>, Never> {
    Task {
      do throws(Failure) {
        return .success(try await macs.cancel(QueuedRef(tab: tab, id: id)))
      } catch { return .failure(error) }
    }
  }

  private func working(_ queued: [UUID] = []) -> RemoteState.Tab { .row("working", queued: queued) }

  private func settle() async { for _ in 0..<20 { await Task.yield() } }

  private func passListTimeout(of macs: RemoteMacs) async {
    await macs.wait { false }
    await settle()
  }

  @Test("予約は、付けた ID で一覧に載ってから、受け付けられたものとして扱い、Mac から届いた順のまま並べる", arguments: [false, true])
  func queuedOnceListed(offersQueue: Bool) async throws {
    let link = FakeLink(mac, tabs: [working()])
    link.canQueueInstructions = offersQueue
    link.replies = [.success(SendInstructionReply(outcome: .queued))]
    let (earlier, attempt) = (UUID(), UUID())
    let macs = try makeMacs(link)
    let queued = queue(attempt, on: macs)
    await wait { link.instructions.count == 1 && link.unanswered == 0 }
    await settle()
    link.replace([working([earlier, attempt])])
    #expect(await queued.value == .success(.queued(isListed: true)))
    #expect(
      macs.all.tab(tab)?.queued
        == [.init(id: earlier, text: "続けて"), .init(id: attempt, text: "続けて")])
    #expect(macs.all.canQueue(in: tab) == offersQueue)
    #expect(
      link.instructions == [
        SendInstructionRequest(tabId: 1, text: "続けて", requestId: attempt, queue: true)
      ])
  }

  @Test("受け付けた後に接続が切れると、つなぎ直した一覧を見てから、載っているかを決める", arguments: [true, false])
  func queuedBeforeDisconnecting(isListed: Bool) async throws {
    let link = FakeLink(mac, tabs: [working()])
    link.replies = [.success(SendInstructionReply(outcome: .queued))]
    link.didInstruct = { link.status = .connecting }
    let attempt = UUID()
    let macs = try makeMacs(link, listTimeout: .zero)
    let queued = queue(attempt, on: macs)
    await wait { link.status == .connecting }
    await passListTimeout(of: macs)
    if isListed { link.replace([working([attempt])]) }
    link.status = .connected
    #expect(await queued.value == .success(.queued(isListed: isListed)))
  }

  @Test(
    "予約の結果のうち、すぐに送られたものには、仮の表示を出さず、受け付けられなかったものには理由を、受け付けられても一覧に載らないものには、載っていないことを返す",
    arguments: [
      (.queued, .success(.queued(isListed: false))),
      (.sent, .success(.sent(.started))),
      (.notStarted, .success(.sent(.notStarted(message: "理由")))),
      (.failed, .failure(.refused(reason: "理由"))), (.unknown, .failure(.unconfirmed)),
    ] as [(SendInstructionReply.Outcome, Result<QueueResult, Failure>)])
  func queueOutcome(
    outcome: SendInstructionReply.Outcome, result: Result<QueueResult, Failure>
  ) async throws {
    let link = FakeLink(mac, tabs: [working()])
    link.conversations = [said("応答")]
    link.replies = [.success(SendInstructionReply(outcome: outcome, message: "理由"))]
    let macs = try makeMacs(link, listTimeout: .zero)
    await macs.read(.conversation(tab))
    let before = macs.conversation(of: tab)
    #expect(await queue(UUID(), on: macs).value == result)
    #expect(macs.conversation(of: tab) == before)
  }

  @Test(
    "応答の前に接続が切れるか、読めない応答が届いた予約は、つなぎ直した一覧に載っていれば受け付けられたものとして扱い、無ければ、送り直せるときだけ、もう一度送信するように求める",
    arguments: [
      (.unreachable(.noResponse, wasSent: true), .unlisted), (.unreadableReply, .unconfirmed),
    ] as [(RequestFailure, Failure)], [true, false])
  func queueAfterReconnecting(
    failure: (RequestFailure, unlisted: Failure), isListed: Bool
  ) async throws {
    let link = FakeLink(mac, tabs: [working()])
    link.status = .unreachable(.noResponse)
    link.replies = [.failure(failure.0)]
    let attempt = UUID()
    let queued = queue(attempt, on: try makeMacs(link))
    await wait { link.instructions.count == 1 && link.unanswered == 0 }
    await settle()
    if isListed { link.replace([working([attempt])]) }
    link.status = .connected
    #expect(
      await queued.value
        == (isListed ? .success(.queued(isListed: true)) : .failure(failure.unlisted)))
  }

  @Test(
    "応答の前に接続が替わった予約も、新しい接続の一覧で判断し、登録し直した Mac には送り直させない",
    arguments: [true, false], [true, false])
  func queueOverReplacedLink(isListed: Bool, keepsRegistration: Bool) async throws {
    let old = FakeLink(mac, tabs: [working()])
    old.isSilent = true
    let new = FakeLink(
      keepsRegistration ? mac : mac.registeredAgain, tabs: [working()])
    new.status = .connecting
    let macs = try makeMacs(old, registering: FakeRegistration(.success(new)))
    macs.resume()
    let attempt = UUID()
    let queued = queue(attempt, on: macs)
    await wait { old.unanswered == 1 }
    #expect(try await register(mac, in: macs) == nil)
    await wait { old.unanswered == 0 }
    if isListed { new.replace([working([attempt])]) }
    new.status = .connected
    let unlisted = keepsRegistration ? Failure.unlisted : .unconfirmed
    #expect(
      await queued.value == (isListed ? .success(.queued(isListed: true)) : .failure(unlisted)))
  }

  @Test("接続方法を変えた後に、届いたか分からない予約を送り直せなかったときは、送信できなかったとは言わず、つながるまで待つ")
  func resendsOverReplacedLink() async throws {
    let old = FakeLink(mac, tabs: [working()])
    old.isSilent = true
    let new = FakeLink(mac, tabs: [working()])
    let macs = try makeMacs(old, registering: FakeRegistration(.success(new)))
    macs.resume()
    let attempt = UUID()
    let first = queue(attempt, on: macs)
    await wait { old.unanswered == 1 }
    #expect(try await register(mac, in: macs) == nil)
    #expect(await first.value == .failure(.unlisted))
    new.replies = [.failure(.unreachable(.noResponse, wasSent: false))]
    new.status = .unreachable(.noResponse)
    let second = queue(attempt, on: macs)
    await wait { new.instructions.count == 1 }
    await settle()
    new.replace([working([attempt])])
    new.status = .connected
    #expect(await second.value == .success(.queued(isListed: true)))
  }

  @Test("一度も送れなかった予約は、一覧を待たずに、つながらない理由を返す") func queueNeverSent() async throws {
    let link = FakeLink(mac, tabs: [working()])
    link.status = .unreachable(.noNetwork)
    link.replies = [.failure(.unreachable(.noNetwork, wasSent: false))]
    #expect(
      await queue(UUID(), on: try makeMacs(link)).value == .failure(.unreachable(.networkOff)))
  }

  @Test("待っている間に登録を解除すると、待つのをやめる") func queueEndsWithRegistration() async throws {
    let link = FakeLink(mac, tabs: [working()])
    link.status = .unreachable(.noResponse)
    link.replies = [.failure(.unreachable(.noResponse, wasSent: true))]
    let macs = try makeMacs(link)
    let queued = queue(UUID(), on: macs)
    await wait { link.instructions.count == 1 && link.unanswered == 0 }
    _ = await macs.unregister(mac.id)
    #expect(await queued.value == .failure(.unconfirmed))
  }

  @Test(
    "取り消しに応答があると、予約が一覧に無ければ、「もう無い」か「確認できない」として扱い、残っていれば、取り消せなかった理由を返す",
    arguments: [
      .init(.success(.notFound), unlisted: .gone, listed: .beingSent),
      .init(.success(.unknown), unlisted: .unconfirmed, listed: .unconfirmed),
      .init(.failure(.unavailable(message: "")), unlisted: .unconfirmed, listed: .unavailable),
    ] as [CancelReply], [true, false])
  func cancelsQueued(reply: CancelReply, isListed: Bool) async throws {
    let id = UUID()
    let link = FakeLink(mac, tabs: [working(isListed ? [id] : [])])
    link.cancelledInstruction = reply.reply
    #expect(
      await cancel(id, on: try makeMacs(link, listTimeout: .zero)).value
        == (isListed ? .failure(reply.listed) : .success(reply.unlisted)))
  }

  struct CancelReply: Sendable {
    let reply: Result<CancelInstructionReply, RequestFailure>
    let unlisted: QueueCancelResult
    let listed: Failure

    init(
      _ outcome: Result<CancelInstructionReply.Outcome, RequestFailure>,
      unlisted: QueueCancelResult, listed: Failure
    ) {
      reply = outcome.map { CancelInstructionReply(outcome: $0) }
      self.unlisted = unlisted
      self.listed = listed
    }
  }

  @Test("取り消したと応答が返ると、行が一覧に残っていても、取り消せたものとして扱い、やり直しには新しい ID を使う")
  func cancelledBeforeListUpdates() async throws {
    let id = UUID()
    let link = FakeLink(mac, tabs: [working([id])])
    let macs = try makeMacs(link)
    for _ in 0..<2 { #expect(await cancel(id, on: macs).value == .success(.cancelled)) }
    #expect(link.instructionCancels.map(\.instructionId) == [id, id])
    #expect(Set(link.instructionCancels.map(\.requestId)).count == 2)
  }

  @Test("取り消しの応答の前に接続が切れると、つなぎ直した一覧を見てから、結果を決める", arguments: [true, false])
  func cancelsAfterReconnecting(isListed: Bool) async throws {
    let id = UUID()
    let link = FakeLink(mac, tabs: [working([id])])
    link.status = .unreachable(.noResponse)
    link.cancelledInstruction = .failure(.unreachable(.noResponse, wasSent: true))
    let cancelled = cancel(id, on: try makeMacs(link))
    await wait { link.instructionCancels.count == 1 && link.unanswered == 0 }
    await settle()
    if !isListed { link.replace([working()]) }
    link.status = .connected
    #expect(
      await cancelled.value == (isListed ? .failure(.noResponse) : .success(.unconfirmed)))
  }

  @Test("予約の並びが変わると、タブの状態が同じでも、会話を読み直す") func rereadsAfterQueueChange() async throws {
    let id = UUID()
    let link = FakeLink(mac, tabs: [working([id])])
    link.conversations = [said("1 回目"), said("2 回目")]
    let macs = try makeMacs(link)
    let reading = Task { await macs.keepReading(.conversation(tab)) }
    await wait { macs.conversation(of: tab) == .loaded(Conversation(nil, "1 回目").inProgress) }
    link.replace([working()])
    await wait { macs.conversation(of: tab) == .loaded(Conversation(nil, "2 回目").inProgress) }
    reading.cancel()
    await reading.value
  }

  @Test(
    "この iPhone から送った指示は、予約の並びだけが変わった読み直しでは、応答を待っているままにし、応答が届くか、次の指示に替わるか、応答が無いまま止まると、送った指示として扱わない",
    arguments: [
      (.row("waiting", at: 9), Conversation("続けて", "続けての応答").inProgress),
      (
        .row("working", at: 9),
        Conversation("次の指示", response: "応答", answersPrompt: false).inProgress
      ), (.row("done", at: 9), Conversation("続けて", response: "応答", answersPrompt: false)),
    ] as [(RemoteState.Tab, Conversation)])
  func keepsSentInstructionAfterQueueChange(
    next: RemoteState.Tab, conversation: Conversation
  ) async throws {
    var sent = Conversation("続けて", response: "応答", answersPrompt: false).inProgress
    sent.isPromptSentHere = true
    let recordAfterSending = try recorded(sent)
    let link = FakeLink(mac, tabs: [.row("done", queued: [UUID()])])
    link.conversations = [said("応答")]
    link.replies = [.success(SendInstructionReply(outcome: .sent))]
    link.didInstruct = { link.conversations = recordAfterSending }
    let macs = try makeMacs(link, listTimeout: .zero)
    await macs.read(.conversation(tab))
    #expect(
      await failure { () throws(Failure) in
        try await macs.instruct(tab, "続けて", attempt: UUID())
      } == nil)
    #expect(macs.conversation(of: tab) == .loaded(sent))
    link.replace([.row("done")])
    await macs.read(.conversation(tab))
    #expect(macs.conversation(of: tab) == .loaded(sent))
    link.conversations = try recorded(conversation)
    link.replace([next])
    await macs.read(.conversation(tab))
    #expect(macs.conversation(of: tab) == .loaded(conversation))
  }

  private func recorded(
    _ conversation: Conversation
  ) throws -> [Result<RemoteConversation, RequestFailure>] {
    let prompt = try #require(conversation.prompt)
    let response = try #require(conversation.response)
    return [
      .success(
        RemoteConversation(
          prompt: .init(text: prompt.text, truncated: false),
          response: .init(
            text: response.text.text, truncated: false, answersPrompt: response.answersPrompt)))
    ]
  }
}
