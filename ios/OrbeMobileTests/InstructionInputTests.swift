import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct InstructionInputTests {
  let macs: HeldMacs
  let state: AppState
  let tab = SampleData.emitTab

  init() {
    macs = HeldMacs(SampleData(now: Date()))
    state = AppState(macs: macs)
  }

  private func open(_ tab: TabRef) {
    state.open(.detail(.tab(tab)))
    state.show()
  }

  private static func macs(offersQueue: Bool) -> HeldMacs {
    var data = SampleData(now: Date())
    for index in data.macs.indices { data.macs[index].offersQueue = offersQueue }
    return HeldMacs(data)
  }

  @Test("実行中の会話には、予約に対応した Mac でだけ、予約の入力欄を出す") func working() {
    let tab = SampleData.rendererTab
    open(tab)
    #expect(state.instructionInput == InstructionInput(tab: tab, isQueued: true))
    let old = AppState(macs: Self.macs(offersQueue: false))
    old.open(.detail(.tab(tab)))
    #expect(old.instructionInput == nil)
  }

  @Test("休止と完了の会話には、すぐに送る入力欄を出す", arguments: [SampleData.docsTab, SampleData.rateTab])
  func finished(tab: TabRef) {
    open(tab)
    #expect(state.instructionInput == InstructionInput(tab: tab, isQueued: false))
  }

  @Test("回答を待つ画面に、予約の入口は出さない", arguments: [SampleData.emitTab, SampleData.gatewayTab])
  func waiting(tab: TabRef) {
    open(tab)
    #expect(state.instructionInput == nil)
  }

  @Test("文を入力している間に許可が届いても、入力欄を閉じず、「回答を選択」を押すと、回答に替わる")
  func keepsInputWhileTyping() {
    macs.sample.setState(.working, of: tab)
    let request = takeRequest()
    open(tab)
    state.startWriting(in: tab)
    putBack(request)
    macs.sample.setState(.waiting, of: tab)
    state.show()
    let input = InstructionInput(tab: tab, isQueued: true, canChooseAnswer: true)
    #expect(state.instructionInput == input)
    state.closeKeyboard(in: tab)
    #expect(state.instructionInput == input)
    state.chooseAnswer()
    #expect(state.instructionInput == nil)
  }

  @Test("予約に対応していない Mac では、入力の途中に許可が届くと、入力欄を閉じる") func closesInputOnOldMac() {
    let old = AppState(macs: Self.macs(offersQueue: false))
    old.open(.detail(.tab(tab)))
    old.startWriting(in: tab)
    #expect(old.instructionInput == nil)
  }

  @Test("入力の途中に指示を受け付けなくなると、理由を示して送信を止め、キーボードを下げると、入力欄を閉じる")
  func explainsWhileTyping() {
    let tab = SampleData.docsTab
    open(tab)
    state.startWriting(in: tab)
    macs.sample.stopAccepting(tab)
    state.show()
    #expect(
      state.instructionInput
        == InstructionInput(
          tab: tab, isQueued: false, note: "現在、指示を受け付けていません", canSend: false))
    state.closeKeyboard(in: tab)
    #expect(state.instructionInput == nil)
  }

  @Test("送信中に許可が届いても入力欄を残し、失敗すると理由を入力欄の上に出し、回答を選んだ後なら知らせに出す", arguments: [false, true])
  func requestWhileSending(choosesAnswer: Bool) async {
    macs.sample.setState(.working, of: tab)
    let request = takeRequest()
    open(tab)
    let operation = Task { await state.instruct(tab, "README も") }
    await macs.waitUntilHeld()
    state.closeKeyboard(in: tab)
    putBack(request)
    macs.sample.setState(.waiting, of: tab)
    state.show()
    #expect(state.instructionInput?.canChooseAnswer == true)
    if choosesAnswer { state.chooseAnswer() }
    await macs.finish(operation, with: .unlisted)
    #expect((state.instructionInput == nil) == choosesAnswer)
    let text = "「emit API の移行」: MacBook Pro に届いたかを確認できません。もう一度送信してください。"
    #expect(state.notice == (choosesAnswer ? Notice(text: text, kind: .warning) : nil))
    #expect(state[instruction: tab].text == "README も")
  }

  @Test(
    "送信中に Mac で実行中に変わったタブでは、拒否された指示の文を残し、失敗を、入力欄が残れば入力欄の上に、残らなければ知らせに出す",
    arguments: [true, false])
  func failureAfterTabStartsWorking(offersQueue: Bool) async throws {
    let tab = SampleData.docsTab
    let macs = Self.macs(offersQueue: offersQueue)
    let state = AppState(macs: macs)
    state.open(.detail(.tab(tab)))
    let operation = Task { await state.instruct(tab, "英語版も") }
    await macs.waitUntilHeld()
    _ = try await macs.sample.instruct(tab, "Mac からの指示", attempt: UUID())
    await macs.finish(operation, with: .unavailable)
    let text = "「ドキュメント更新」: MacBook Pro が受け付けませんでした。時間をおいて、もう一度送信してください。"
    #expect((state.instructionInput != nil) == offersQueue)
    #expect(state.notice == (offersQueue ? nil : Notice(text: text, kind: .warning)))
    #expect(state[instruction: tab].text == "英語版も")
    #expect(state.failure(of: .instruct(tab)) == .unavailable)
  }

  @Test("送信に成功するか、画面を離れると、入力の途中とみなすのをやめる", arguments: [false, true])
  func stopsWriting(leaves: Bool) async {
    let tab = SampleData.rendererTab
    open(tab)
    state.startWriting(in: tab)
    if leaves {
      state.path = []
    } else {
      await macs.finish(Task { await state.instruct(tab, "README も") })
    }
    #expect(state.writing == nil)
  }

  @Test("問い合わせが終わった後も、開いた画面がどのタブの会話かを覚えている") func keepsTab() throws {
    let request = Subject.request(SampleData.emitRequest)
    state.open(.detail(request))
    #expect(state.show()?.tab == tab)
    macs.sample.endOnMac(SampleData.emitRequest)
    let ended = try #require(state.show())
    #expect(ended.tab == tab)
    #expect(ended.answerableRequest == nil)
  }

  @Test(
    "ジョブと背景の会話の問い合わせには、予約の入るタブが無い",
    arguments: [
      SampleData.jobRequest, SampleData.scopedRequest,
    ])
  func requestWithoutTab(request: RequestRef) throws {
    let state = AppState.sample(including: .scopedPermission)
    #expect(try state.detail(.request(request)).tab == nil)
  }

  private func takeRequest() -> Mac.Request? {
    let id = SampleData.emitRequest.id
    let request = macs.all[tab.mac]?.contents?.requests.first { $0.id == id }
    macs.sample.update(tab.mac) { $0.requests.removeAll { $0.id == id } }
    return request
  }

  private func putBack(_ request: Mac.Request?) {
    macs.sample.update(tab.mac) { $0.requests += [request].compactMap(\.self) }
  }
}
