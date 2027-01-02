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

  @Test(
    "実行中の会話には、予約に対応した Mac でだけ予約の入力欄を、完了の会話にはすぐに送る入力欄を出し、回答を待つ画面には出さない",
    arguments: [
      ((SampleData.rendererTab, true), true), ((SampleData.rendererTab, false), nil),
      ((SampleData.docsTab, true), false), ((SampleData.emitTab, true), nil),
    ] as [((TabRef, Bool), Bool?)])
  func input(opened: (tab: TabRef, offersQueue: Bool), isQueued: Bool?) {
    let state = AppState(macs: Self.macs(offersQueue: opened.offersQueue))
    state.open(.detail(.tab(opened.tab)))
    #expect(
      state.instructionInput == isQueued.map { InstructionInput(tab: opened.tab, isQueued: $0) })
  }

  @Test("ジョブが使用中のタブには、実行中でも、予約の入力欄を出さない") func heldByJob() {
    let tab = SampleData.rendererTab
    macs.sample.update(tab.mac) { contents in
      for index in contents.tabs.indices where contents.tabs[index].id == tab.id {
        contents.tabs[index].isHeldByJob = true
      }
    }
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

  @Test("予約に対応していない Mac では、入力の途中に指示を受け付けなくなると、入力欄を閉じる") func closesInputOnOldMac() {
    let tab = SampleData.docsTab
    let macs = Self.macs(offersQueue: false)
    let old = AppState(macs: macs)
    old.open(.detail(.tab(tab)))
    old.show()
    old.startWriting(in: tab)
    macs.sample.stopAccepting(tab)
    old.show()
    #expect(old.instructionInput == nil)
  }

  enum RequestWhileSending: CaseIterable {
    case stays, choosesAnswer, movesToMac
  }

  @Test(
    "送信中に許可が届いても入力欄を残し、失敗すると理由を入力欄の上に出し、「回答を選択」を押したか、Mac でだけ回答できる許可に変わって入力欄が消えるときは、知らせに出す",
    arguments: RequestWhileSending.allCases)
  func requestWhileSending(change: RequestWhileSending) async {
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
    switch change {
    case .stays: break
    case .choosesAnswer: state.chooseAnswer()
    case .movesToMac:
      macs.sample.setAnswerable(false, SampleData.emitRequest)
      state.show()
    }
    await macs.finish(operation, with: .unlisted)
    #expect((state.instructionInput != nil) == (change == .stays))
    let text = "「emit API の移行」: MacBook Pro に届いたかを確認できません。もう一度送信してください。"
    #expect(state.notice == (change == .stays ? nil : Notice(text: text, kind: .warning)))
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

  @Test("予約が受け付けられた後か、画面を離れた後に許可が届くと、入力欄を残さず、回答に替える", arguments: [false, true])
  func stopsWriting(leaves: Bool) async {
    macs.sample.setState(.working, of: tab)
    let request = takeRequest()
    open(tab)
    state.startWriting(in: tab)
    if leaves {
      state.path = []
      open(tab)
    } else {
      await macs.finish(Task { await state.instruct(tab, "README も") })
    }
    putBack(request)
    macs.sample.setState(.waiting, of: tab)
    state.show()
    #expect(state.instructionInput == nil)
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
