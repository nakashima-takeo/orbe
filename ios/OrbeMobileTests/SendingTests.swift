import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct SendingTests {
  let macs: HeldMacs
  let state: AppState
  let docs = Subject.tab(SampleData.docsTab)
  let allow = SampleTexts.permissionChoices[0]
  let workspace = WorkspaceRef(mac: SampleData.macBookPro, id: SampleData.core.id)

  init() {
    macs = HeldMacs(SampleData(now: Date()))
    state = AppState(macs: macs)
  }

  func instruct(_ text: String = "英語版も") -> Task<Void, Never> {
    Task { await state.instruct(SampleData.docsTab, text) }
  }

  @Test("送信中は、同じ対象への 2 回目を送らず、終わると送れる") func sendsOnce() async {
    let first = Task { await state.choose(allow, for: SampleData.emitRequest) }
    await macs.waitUntilHeld()
    #expect(state.isSending(.answer(SampleData.emitRequest)))
    #expect(
      SampleTexts.permissionChoices.filter { state.isSending($0, for: SampleData.emitRequest) }
        == [allow])
    await state.choose(allow, for: SampleData.emitRequest)
    #expect(macs.calls == 1)
    await macs.finish(first, with: .noResponse)
    #expect(!state.isSending(.answer(SampleData.emitRequest)))
    #expect(state.failure(of: .answer(SampleData.emitRequest)) == .noResponse)
    let second = Task { await state.choose(allow, for: SampleData.emitRequest) }
    await macs.finish(second)
    #expect(state.failure(of: .answer(SampleData.emitRequest)) == nil)
    #expect(macs.calls == 2)
  }

  @Test("送信中に画面を離れると、成功しても画面は移らず、送ったことだけを知らせる") func successAfterLeaving() async {
    state.open(.detail(docs))
    let operation = instruct()
    await macs.waitUntilHeld()
    state.path = [.settings()]
    await macs.finish(operation)
    #expect(state.path == [.settings()])
    #expect(state.notice == Notice(text: "送信しました"))
  }

  @Test("画面を離れた後に失敗すると、対象と理由を知らせに出し、書いた文を残す") func failureAfterLeaving() async {
    state.open(.newConversation(workspace))
    state[opening: workspace].text = "直して"
    let operation = Task { await state.start(in: workspace, agent: "codex") }
    await macs.waitUntilHeld()
    state.path = []
    await macs.finish(operation, with: .refused(reason: "フォルダーがありません。"))
    #expect(state.notice == Notice(text: "「orbe-core」: フォルダーがありません。", kind: .warning))
    #expect(state[opening: workspace].text == "直して")
    #expect(state[opening: workspace].agent == "codex")
    state.dismissNotice()
    #expect(state.notice == nil)
  }

  @Test(
    "応答が届かなかった送り直しには同じ ID を使い、結果が届いた後のやり直しには新しい ID を使う",
    arguments: [
      (.noResponse, true), (.unreachable(.noAnswer), true), (.unconfirmed, false),
      (.unavailable, false),
    ] as [(Failure, Bool)])
  func reusesAttempt(failure: Failure, isSame: Bool) async {
    await macs.finish(instruct(), with: failure)
    #expect(state[instruction: SampleData.docsTab].text == "英語版も")
    await macs.finish(instruct(), with: failure)
    #expect((macs.attempts[0] == macs.attempts[1]) == isSame)
  }

  @Test("文を直すか、タブの状態が変わった後に送ると、新しい ID になる") func changedInstructionIsNewAttempt() async {
    await macs.finish(instruct(), with: .noResponse)
    await macs.finish(instruct("英語版を"), with: .noResponse)
    #expect(macs.attempts[0] != macs.attempts[1])
    _ = try? await macs.sample.instruct(SampleData.docsTab, "Mac からの指示", attempt: UUID())
    await macs.finish(instruct("英語版を"), with: .noResponse)
    #expect(macs.attempts[1] != macs.attempts[2])
  }

  @Test("指示の送信中にタブが受け付けない状態になっても、結果が出るまで入力欄のままにする")
  func keepsComposerWhileSending() async throws {
    let tab = SampleData.ciTab
    let screen = Detail.Content.screen(SampleTexts.ciScreen)
    let operation = Task { await state.instruct(tab, "もう一度") }
    await macs.waitUntilHeld()
    macs.sample.stopAccepting(tab)
    #expect(try state.detail(.tab(tab)).body == .content(screen, .reply(tab)))
    await macs.finish(operation, with: .noResponse)
    #expect(
      try state.detail(.tab(tab)).body == .content(screen, .status("現在、指示を受け付けていません")))
  }

  @Test("動き出していない指示は、端末の文字と、Mac で確認する案内を出し、状態が変わると消える") func notStarted() async throws {
    macs.start = .notStarted(message: nil)
    let tab = SampleData.ciTab
    state.open(.detail(.tab(tab)))
    await macs.finish(Task { await state.instruct(tab, "もう一度") })
    #expect(state.notice == nil)
    #expect(state[instruction: tab].text.isEmpty)
    #expect(
      try state.detail(.tab(tab)).body
        == .content(
          .screen(SampleTexts.ciScreen), .status("まだ動き出していません。Mac mini で確認してください。")))
    _ = try await macs.sample.instruct(tab, "もう一度", attempt: UUID())
    #expect(
      try state.detail(.tab(tab)).body
        == .content(.conversation(Conversation("もう一度")), .working))
  }

  @Test("端末の文字が無いタブで動き出していない指示は、Mac から届いた理由を出す") func notStartedWithoutScreen() async throws {
    let macs = HeldMacs(SampleData(now: Date(), including: .dormantTab))
    let state = AppState(macs: macs)
    macs.start = .notStarted(message: "フォルダーが信頼されていません。")
    let tab = SampleData.dormantTab
    await macs.finish(Task { await state.instruct(tab, "もう一度") })
    #expect(
      try state.detail(.tab(tab)).body
        == .content(
          .message("フォルダーが信頼されていません。"), .status("まだ動き出していません。MacBook Pro で確認してください。")))
  }

  @Test("登録し直した Mac には、届いたか分からない送信を同じ ID で送り直さず、会話の確認を求める") func registrationEndsAttempts() async {
    let mac = SampleData.macBookPro
    state[opening: workspace].text = "直して"
    await macs.finish(
      Task { await state.start(in: workspace, agent: "claude") }, with: .noResponse)
    let registration = Registration(macID: mac, macName: "MacBook Pro", code: "")
    #expect(await state.register(registration, deviceName: "iPhone") == nil)
    #expect(state.failure(of: .start(workspace)) == .unconfirmed)
    #expect(state[opening: workspace].text == "直して")
    await macs.finish(
      Task { await state.start(in: workspace, agent: "claude") }, with: .noResponse)
    #expect(macs.attempts[0] != macs.attempts[1])
  }

  @Test("完了のタブは、アプリを使った後に背面へ回したときだけ既読にする") func marksReadOnlyAfterUse() async throws {
    state.open(.detail(docs))
    let opened = try state.detail(docs).header.state
    await state.suspend()
    #expect(try state.detail(docs).header.state == opened)
    state.resume()
    await state.suspend()
    #expect(try state.detail(docs).header.state == .idle)
  }

  @Test("先に回答済みだった問い合わせは、そのことを知らせ、その会話に残る") func alreadyAnswered() async {
    macs.receipt = .alreadyAnswered
    let subject = Subject.tab(SampleData.emitTab)
    state.open(.detail(subject))
    await macs.finish(Task { await state.choose(allow, for: SampleData.emitRequest) })
    #expect(state.notice == Notice(text: "すでに回答済みです"))
    #expect(state.path == [.detail(subject)])
  }

  @Test("会話の開始以外の操作を送信中の Mac は、登録を解除できない") func busyMacIsNotUnregistered() async {
    let start = Task { await state.start(in: workspace, agent: "claude") }
    await macs.waitUntilHeld()
    #expect(state.canUnregister(SampleData.macBookPro))
    await macs.finish(start)
    let instruction = instruct()
    await macs.waitUntilHeld()
    #expect(!state.canUnregister(SampleData.macBookPro))
    #expect(state.canUnregister(SampleData.macMini))
    await state.unregister(SampleData.macBookPro)
    #expect(state.macs.all.count == 2)
    await macs.finish(instruction)
    #expect(state.canUnregister(SampleData.macBookPro))
  }
}
