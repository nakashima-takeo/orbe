import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct QueueTests {
  let macs: HeldMacs
  let state: AppState
  let tab = SampleData.nightTab
  let allow = SampleTexts.permissionChoices[0]

  init() {
    macs = HeldMacs(SampleData(now: Date()))
    state = AppState(macs: macs)
    state.open(.detail(.tab(tab)))
  }

  private var queued: [Mac.QueuedInstruction] { macs.all.tab(tab)?.queued ?? [] }

  private func send(_ text: String = "README も") -> Task<Void, Never> {
    Task { await state.instruct(tab, text) }
  }

  private func setState(_ agentState: Mac.AgentState, of tab: TabRef? = nil) {
    macs.sample.setState(agentState, of: tab ?? self.tab)
  }

  private func queue(_ texts: [String] = ["テストも"], in tab: TabRef? = nil) -> [QueuedRef] {
    let tab = tab ?? self.tab
    let instructions = texts.map { Mac.QueuedInstruction(id: UUID(), text: $0) }
    macs.sample.update(tab.mac) { contents in
      guard let index = contents.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
      contents.tabs[index].queued = instructions
    }
    return instructions.map { QueuedRef(tab: tab, id: $0.id) }
  }

  @Test("実行中の会話に送信すると、付けた ID のまま予約になり、画面は移らず、文を消して知らせる") func queues() async {
    await macs.finish(send())
    #expect(queued == [.init(id: macs.attempts[0], text: "README も")])
    #expect(state[instruction: tab] == InstructionDraft())
    #expect(state.notice == Notice(text: "予約しました"))
    #expect(state.path == [.detail(.tab(tab))])
  }

  @Test("受け付けられたのに一覧に無い予約は、文を消し、画面を離れていなくても、会話の確認を求める") func queuedButNotListed() async {
    macs.queueResult = .queued(isListed: false)
    await macs.finish(send())
    #expect(state[instruction: tab].text.isEmpty)
    #expect(
      state.notice
        == Notice(text: "予約は受け付けられましたが、一覧にはありません。会話を確認してください。", kind: .warning))
  }

  @Test("予約として送った指示がすぐに送られると、送信したことを知らせ、動き出していなければ、文と入力欄を残す")
  func sentAtOnce() async throws {
    macs.queueResult = .sent(.started)
    await macs.finish(send())
    #expect(state.notice == Notice(text: "送信しました"))
    #expect(state[instruction: tab].text.isEmpty)
    macs.queueResult = .sent(.notStarted(message: nil))
    let second = send()
    await macs.waitUntilHeld()
    setState(.idle)
    await macs.finish(second)
    #expect(state[instruction: tab].text == "README も")
    #expect(state.stall(of: tab) != nil)
    #expect(state.instructionInput?.tab == tab)
  }

  @Test("届いたか分からない予約は、会話が止まった後も、同じ ID のまま予約として送り直し、文を直すと ID を替える")
  func resendsWithSameID() async {
    await macs.finish(send(), with: .unlisted)
    #expect(state[instruction: tab].text == "README も")
    #expect(state.failure(of: .instruct(tab)) == .unlisted)
    setState(.idle)
    #expect(state.failure(of: .instruct(tab)) == .unlisted)
    #expect(state.instructionInput?.isQueued == true)
    await macs.finish(Task { await state.instruct(tab) }, with: .unlisted)
    #expect(Set(macs.attempts).count == 1)
    macs.queueResult = .queued(isListed: true)
    await macs.finish(send("README の英語版も"), with: .unlisted)
    #expect(Set(macs.attempts).count == 2)
  }

  @Test(
    "結果が届いた予約と、会話の確認を求めた予約を、もう一度送るときは、新しい ID を使う",
    arguments: [
      Failure.unconfirmed, .refused(reason: "予約した指示が 10 件あります。"), .unavailable,
    ])
  func resendsWithNewID(failure: Failure) async {
    await macs.finish(send(), with: failure)
    #expect(state.notice == nil)
    await macs.finish(Task { await state.instruct(tab) })
    #expect(Set(macs.attempts).count == 2)
  }

  @Test("指示として送って届いたか分からないままタブが実行中に変わると、会話の確認を求め、その後は、新しい ID の予約になる")
  func instructionBecomesQueued() async {
    setState(.idle)
    await macs.finish(send(), with: .noResponse)
    setState(.working)
    #expect(state.failure(of: .instruct(tab)) == .unconfirmed)
    await macs.finish(Task { await state.instruct(tab) })
    #expect(queued.map(\.id) == [macs.attempts[1]])
    #expect(Set(macs.attempts).count == 2)
  }

  @Test("予約の送信中と取り消し中でも、登録を解除でき、送信中に登録し直しても解除できる") func doesNotBlockUnregistering() async {
    let sending = send()
    await macs.waitUntilHeld()
    macs.registrationOutcome = .registered
    let registration = Registration(macID: tab.mac, macName: "Mac mini", code: "")
    #expect(await state.register(registration, deviceName: "iPhone") == nil)
    #expect(state.canUnregister(tab.mac))
    await macs.finish(sending, with: .unconfirmed)
    let ref = queue()[0]
    let cancelling = Task { await state.cancel(ref) }
    await macs.waitUntilHeld()
    #expect(state.isSending(.cancelQueued(ref)))
    #expect(state.canUnregister(tab.mac))
    await macs.finish(cancelling)
  }

  @Test("取り消せた予約は、一覧から消えるまで、取り消し中のままにし、取り消しをもう一度送らない") func cancels() async {
    let refs = queue(["1", "2"])
    macs.queueCancelResult = .cancelled
    await macs.finish(Task { await state.cancel(refs[0]) })
    #expect(state.isInProgress(.cancelQueued(refs[0])))
    #expect(!state.isInProgress(.cancelQueued(refs[1])))
    #expect(state.notice == nil)
    await state.cancel(refs[0])
    #expect(macs.calls == 1)
  }

  @Test(
    "取り消す前に無くなっていた予約と、取り消せたか分からない予約は、画面を離れていなくても、会話の確認を求める",
    arguments: [
      (.gone, "予約はすでにありません。送信されている場合があるため、会話を確認してください。"),
      (.unconfirmed, "取り消せたかを確認できません。会話を確認してください。"),
    ] as [(QueueCancelResult, String)], [false, true])
  func cancelWithoutRow(result: (QueueCancelResult, text: String), leaves: Bool) async {
    let ref = queue()[0]
    macs.queueCancelResult = result.0
    let operation = Task { await state.cancel(ref) }
    await macs.waitUntilHeld()
    if leaves { state.path = [] }
    await macs.finish(operation)
    let text = (leaves ? "「夜間テストの失敗」: " : "") + result.text
    #expect(state.notice == Notice(text: text, kind: .warning))
    #expect(!state.isInProgress(.cancelQueued(ref)))
  }

  @Test("取り消せなかった予約は、行が見えていれば行に、画面を離れていれば知らせに理由を出し、やり直せる", arguments: [false, true])
  func cancelFailure(leaves: Bool) async {
    let ref = queue()[0]
    let operation = Task { await state.cancel(ref) }
    await macs.waitUntilHeld()
    if leaves { state.path = [] }
    await macs.finish(operation, with: .beingSent)
    #expect(state.failure(of: .cancelQueued(ref)) == .beingSent)
    #expect(
      state.notice
        == (leaves
          ? Notice(text: "「夜間テストの失敗」: 取り消せませんでした。送信の処理中の予約は、取り消せません。", kind: .warning) : nil))
    await macs.finish(Task { await state.cancel(ref) })
    #expect(queued.isEmpty)
  }

  @Test(
    "取り消しの失敗の文は、送信の失敗の文と分ける",
    arguments: [
      (.unreachable(.noAnswer), "取り消せませんでした。Mac mini に接続できません。"),
      (.beingSent, "取り消せませんでした。送信の処理中の予約は、取り消せません。"),
      (.noResponse, "取り消せませんでした。もう一度取り消してください。"),
    ] as [(Failure, String)])
  func cancelFailureText(failure: Failure, text: String) {
    let ref = QueuedRef(tab: tab, id: UUID())
    #expect(failure.text(of: .cancelQueued(ref), on: "Mac mini") == text)
  }

  @Test("一覧は、入力を始めるか、回答できる問い合わせが届くか、画面を離れると閉じる") func closesQueue() {
    _ = queue(["1", "2"])
    state.show()
    state.toggleQueue(of: tab)
    #expect(state.openQueue == tab)
    state.startWriting(in: tab)
    #expect(state.openQueue == nil)
    state.toggleQueue(of: tab)
    state.path = []
    #expect(state.openQueue == nil)

    state.open(.detail(.tab(SampleData.emitTab)))
    state.toggleQueue(of: SampleData.emitTab)
    state.show()
    #expect(state.openQueue == nil)
    state.toggleQueue(of: SampleData.emitTab)
    state.show()
    #expect(state.openQueue == SampleData.emitTab)
  }
  @Test("予約が無ければ行を出さず、2 件以上のときだけ開き、止まっている会話では、いつ送信されるかを示す") func showsQueue() throws {
    #expect(state.openDetail.flatMap { InstructionQueue($0, in: state) } == nil)
    _ = queue(["1"])
    state.toggleQueue(of: tab)
    var shown = try shownQueue()
    #expect(shown.items.map(\.text) == ["1"])
    #expect(!shown.isOpen)
    #expect(shown.note == nil)
    _ = queue(["1", "2"])
    setState(.idle)
    shown = try shownQueue()
    #expect(shown.isOpen)
    #expect(shown.note == "次にターンが完了すると、送信されます。")
  }

  @Test("問い合わせから開いた画面でも、そのタブの予約を出し、問い合わせが終わった後は、送られた予約を残さない") func queueAfterRequest()
    throws
  {
    let request = SampleData.emitRequest
    _ = queue(["1", "2"], in: SampleData.emitTab)
    state.path = [.detail(.request(request))]
    state.show()
    #expect(try shownQueue().items.count == 2)
    macs.sample.endOnMac(request)
    macs.sample.sendQueued(in: SampleData.emitTab)
    state.show()
    #expect(try shownQueue().items.map(\.text) == ["2"])
  }

  private func shownQueue() throws -> InstructionQueue {
    try #require(state.openDetail.flatMap { InstructionQueue($0, in: state) })
  }
}
