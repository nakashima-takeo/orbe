import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

private let before = Conversation(nil, "応答")
private let sent = before.followed(by: "続けて")

extension RemoteMacsTests {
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

  private func macs(
    _ link: FakeLink, answering outcome: SendInstructionReply.Outcome = .sent
  ) async throws -> RemoteMacs {
    link.conversations = [said("応答")]
    link.replies = [.success(SendInstructionReply(outcome: outcome))]
    let macs = try makeMacs(link, listTimeout: .zero)
    await macs.read(.conversation(tab))
    return macs
  }

  private func send(on macs: RemoteMacs) async throws {
    _ = try await macs.instruct(tab, "続けて", attempt: UUID())
  }

  @Test("送った指示は、受け付けられてから、Mac の会話に載るまでの間も、読み直した会話の続きに出し、動き出していなければ出さない", arguments: [true, false])
  func showsSentInstructionUntilRecorded(isAccepted: Bool) async throws {
    let link = FakeLink(mac, tabs: [.row("done", queued: [UUID()])])
    let macs = try await macs(link, answering: isAccepted ? .sent : .notStarted)
    try await send(on: macs)
    #expect(macs.conversation(of: tab) == .loaded(isAccepted ? sent : before))
    link.replace([.row("idle")])
    await macs.read(.conversation(tab))
    #expect(macs.conversation(of: tab) == .loaded(isAccepted ? sent : before))
  }

  @Test(
    "送信の結果より先に読み直した会話は、結果が届いても変えず、応答待ちなら、その指示を、読んだときからこの iPhone の指示として扱う",
    arguments: [
      (.row("working", at: 9), sent), (.row("done", at: 9), Conversation("続けて", "続けての応答")),
      (.row("done"), Conversation("続けて", "続けての応答")),
    ] as [(RemoteState.Tab, Conversation)])
  func keepsConversationReadBeforeReply(
    row: RemoteState.Tab, conversation: Conversation
  ) async throws {
    let link = FakeLink(mac, tabs: [.row("done")])
    let macs = try await macs(link)
    link.isSilent = true
    let sending = Task { try await send(on: macs) }
    await wait { link.unanswered == 1 }
    link.conversations = try recorded(conversation)
    link.replace([row])
    await macs.read(.conversation(tab))
    #expect(macs.conversation(of: tab) == .loaded(conversation))
    link.isSilent = false
    try await sending.value
    #expect(macs.conversation(of: tab) == .loaded(conversation))
  }

  @Test("この iPhone から送った指示は、画面を閉じている間に予約の並びが変わっても、開き直すと、送った指示として扱う")
  func keepsSentInstructionAfterReopening() async throws {
    let link = FakeLink(mac, tabs: [.row("done")])
    let macs = try await macs(link)
    try await send(on: macs)
    link.conversations = try recorded(sent)
    link.replace([.row("working", at: 9, queued: [UUID()])])
    await macs.read(.conversation(tab))
    link.replace([.row("working", at: 9)])
    let reading = Task { await macs.keepReading(.conversation(tab)) }
    await wait { link.reads == 4 && macs.conversation(of: tab) != .loading }
    #expect(macs.conversation(of: tab) == .loaded(sent))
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
      ),
      (
        .row("working", at: 9),
        Conversation("続けて", response: "続けての応答", answersPrompt: false).inProgress
      ), (.row("done", at: 9), Conversation("続けて", response: "応答", answersPrompt: false)),
    ] as [(RemoteState.Tab, Conversation)])
  func keepsSentInstructionAfterQueueChange(
    next: RemoteState.Tab, conversation: Conversation
  ) async throws {
    let recordAfterSending = try recorded(sent)
    let link = FakeLink(mac, tabs: [.row("done", queued: [UUID()])])
    let macs = try await macs(link)
    link.didInstruct = { link.conversations = recordAfterSending }
    try await send(on: macs)
    #expect(macs.conversation(of: tab) == .loaded(sent))
    link.replace([.row("done")])
    await macs.read(.conversation(tab))
    #expect(macs.conversation(of: tab) == .loaded(sent))
    link.conversations = try recorded(conversation)
    link.replace([next])
    await macs.read(.conversation(tab))
    #expect(macs.conversation(of: tab) == .loaded(conversation))
  }

  @Test("休眠中の会話へ送った指示が、応答の無いまま止まり、会話が休眠に戻ると、実行中の指示として扱わない")
  func endsWaitingBeforeSleeping() async throws {
    let dormant = RemoteState.Tab.row(nil, isDormant: true)
    let link = FakeLink(mac, tabs: [dormant])
    let macs = try await macs(link)
    try await send(on: macs)
    link.conversations = try recorded(sent)
    for row in [RemoteState.Tab.row("done", at: 9), dormant] {
      link.replace([row])
      await macs.read(.conversation(tab))
    }
    var stopped = Conversation("続けて", response: "応答", answersPrompt: false)
    stopped.isAwaitingResponse = true
    #expect(macs.conversation(of: tab) == .loaded(stopped))
  }
}
