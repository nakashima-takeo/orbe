import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

private let before = Conversation(nil, "応答")
private let sent = Conversation("続けて", response: "応答", answersPrompt: false).sentHere
private let answered = Conversation("続けて", "続けての応答")
private let stopped = Conversation("続けて", response: "応答", answersPrompt: false)

private func recorded(
  _ conversation: Conversation
) -> Result<RemoteConversation, RequestFailure> {
  .success(
    RemoteConversation(
      prompt: conversation.prompt.map { .init(text: $0.text, truncated: false) },
      response: conversation.response.map {
        .init(text: $0.text.text, truncated: false, answersPrompt: $0.answersPrompt)
      }))
}

extension RemoteMacsTests {
  private func send(on macs: RemoteMacs) async throws {
    #expect(try await macs.instruct(tab, "続けて", attempt: UUID()) == .started)
  }

  struct EarlyRead: Sendable {
    var from = RemoteState.Tab.row("done")
    var isReadBefore = true
    let to: RemoteState.Tab
    let read: Result<RemoteConversation, RequestFailure>
    let shown: Conversation
  }

  @Test(
    "送信の結果より先に会話を読み終えていても、送った指示が載っていなければ会話の続きに示し、載っていればこの iPhone の指示として扱う（ただし、応答が届いているか、止まっていれば、会話を変えない）",
    arguments: [
      .init(to: .row("done", at: 9), read: recorded(answered), shown: answered),
      .init(
        isReadBefore: false, to: .row("done", at: 9), read: recorded(answered), shown: answered),
      .init(
        to: .row("working", at: 9), read: recorded(answered), shown: answered.inProgress),
      .init(to: .row("done", at: 9), read: recorded(stopped), shown: stopped),
      .init(to: .row("working", at: 9), read: recorded(sent), shown: sent),
      .init(
        from: .row(nil, kind: "harness", isDormant: true),
        to: .row("working", at: 9, kind: "harness"), read: recorded(before), shown: sent),
      .init(
        from: .row(nil, kind: "harness", isDormant: true), isReadBefore: false,
        to: .row("working", at: 9, kind: "harness"), read: recorded(before), shown: sent),
      .init(to: .row("working", at: 9), read: .failure(.notFound), shown: sent),
      .init(
        isReadBefore: false, to: .row("working", at: 9), read: .failure(.notFound),
        shown: Conversation("続けて", response: nil).sentHere),
    ] as [EarlyRead])
  func keepsConversationReadBeforeReply(_ early: EarlyRead) async throws {
    let link = FakeLink(mac, tabs: [early.from])
    link.conversations = [recorded(before)]
    link.replies = [.success(SendInstructionReply(outcome: .sent))]
    link.isSilent = true
    let macs = try makeMacs(link)
    if early.isReadBefore { await macs.read(.conversation(tab)) }
    let sending = Task { try await send(on: macs) }
    await wait { link.unanswered == 1 }
    link.conversations = [early.read]
    link.replace([early.to])
    await macs.read(.conversation(tab))
    link.isSilent = false
    try await sending.value
    #expect(macs.conversation(of: tab) == .loaded(early.shown))
  }

  @Test("ターンを始めない指示は、読み直しても Mac の会話に載っていなければ、元の会話に戻す")
  func dropsInstructionThatStartsNoTurn() async throws {
    let link = FakeLink(mac, tabs: [.row("done")])
    link.conversations = [recorded(before)]
    link.replies = [.success(SendInstructionReply(outcome: .sent))]
    let macs = try makeMacs(link, listTimeout: .zero)
    await macs.read(.conversation(tab))
    try await send(on: macs)
    #expect(macs.conversation(of: tab) == .loaded(before))
  }

  @Test(
    "この iPhone から送った指示は、予約の並びだけが変わった読み直しでは、応答を待ったままにし、応答が届くか、次の指示に替わるか、応答が無いまま止まると、この iPhone の指示として扱うのをやめる",
    arguments: [
      (.row("waiting", at: 9), answered.inProgress),
      (
        .row("working", at: 9),
        Conversation("次の指示", response: "応答", answersPrompt: false).inProgress
      ),
      (
        .row("working", at: 9),
        Conversation("続けて", response: "続けての応答", answersPrompt: false).inProgress
      ), (.row("done", at: 9), stopped),
    ] as [(RemoteState.Tab, Conversation)])
  func keepsSentInstructionAfterQueueChange(
    next: RemoteState.Tab, conversation: Conversation
  ) async throws {
    let link = FakeLink(mac, tabs: [.row("done", queued: [UUID()])])
    link.conversations = [recorded(before)]
    link.replies = [.success(SendInstructionReply(outcome: .sent))]
    link.didInstruct = { link.conversations = [recorded(sent)] }
    let macs = try makeMacs(link, listTimeout: .zero)
    await macs.read(.conversation(tab))
    try await send(on: macs)
    #expect(macs.conversation(of: tab) == .loaded(sent))
    link.replace([.row("done")])
    await macs.read(.conversation(tab))
    #expect(macs.conversation(of: tab) == .loaded(sent))
    link.conversations = [recorded(conversation)]
    link.replace([next])
    await macs.read(.conversation(tab))
    #expect(macs.conversation(of: tab) == .loaded(conversation))
  }
}
