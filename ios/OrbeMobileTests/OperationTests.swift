import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct OperationTests {
  struct Reply {
    let tab: TabRef
    let label: String
    var text: String?
  }

  let now = Date()

  func makeState(
    including extra: SampleData.Extra? = nil,
    failingOnce failures: [SampleMacs.Operation: Failure] = [:]
  ) -> AppState { .sample(including: extra, failingOnce: failures, now: now) }

  @Test("質問に答えると、実行中に移り、その会話に残る") func answeringQuestionsStaysInConversation() async throws {
    let state = makeState()
    let subject = Subject.tab(SampleData.gatewayTab)
    state.open(.detail(subject))
    let (ref, content) = try state.request(of: subject)
    let questions = SampleTexts.cleanupQuestions
    #expect(
      content == .questions(Questions(items: questions, choices: [SampleTexts.interrupt])))
    var draft = QuestionDraft(questions)
    #expect(draft.isPicked(.option("0")))
    draft.pick(.option("1"))
    draft.move(to: 1)
    draft.pick(.freeText)
    draft.freeText = "夜だけ消す"
    #expect(
      draft.answers == [
        QuestionAnswer(question: "0", options: ["1"]),
        QuestionAnswer(question: "1", text: "夜だけ消す"),
      ])
    state[draft: ref, questions] = draft
    await state.submit(questions, to: ref)
    #expect(state.path == [.detail(subject)])
    #expect(state.notice == Notice(text: "回答を送信しました"))
    #expect(state.agents.waiting.count == 2)
    #expect(state.agents.working.first?.title == "deploy スクリプトの整理")
    #expect(state.agents.working.first?.since == now)
    let body = try state.detail(subject).body
    #expect(
      body == .content(.conversation(Conversation("deploy スクリプトを整理して").inProgress), .working))
  }

  @Test("回答の送信に失敗すると、回答を残したまま画面にとどまり、もう一度送信でき、別の質問へ移ると失敗の表示が消える")
  func failedAnswerCanBeRetried() async throws {
    let state = makeState(failingOnce: [.answer: .noResponse])
    let route = Route.detail(.tab(SampleData.gatewayTab))
    let ref = SampleData.gatewayRequest
    let questions = SampleTexts.cleanupQuestions
    state.open(route)
    var draft = QuestionDraft(questions)
    draft.pick(.option("1"))
    draft.move(to: 1)
    draft.pick(.freeText)
    draft.freeText = "夜だけ消す"
    state[draft: ref, questions] = draft
    await state.submit(questions, to: ref)
    #expect(state.failure(of: .answer(ref)) == .noResponse)
    #expect(state[draft: ref, questions] == draft)
    #expect(state.path == [route])
    #expect(state.notice == nil)
    #expect(state.agents.waiting.count == 3)
    state.move(to: 0, in: questions, for: ref)
    #expect(state.failure(of: .answer(ref)) == nil)
    await state.submit(questions, to: ref)
    #expect(state.path == [route])
    #expect(state.notice == Notice(text: "回答を送信しました"))
  }

  @Test(
    "答えると、その会話に残り、送ったことの知らせが出て、待ちから実行中に移る",
    arguments: [
      Reply(tab: SampleData.emitTab, label: "今回のみ許可"),
      Reply(tab: SampleData.emitTab, label: "常に許可（このプロジェクト）"),
      Reply(tab: SampleData.emitTab, label: "拒否"),
      Reply(tab: SampleData.reconnectTab, label: "承認（編集ごとに確認）"),
      Reply(
        tab: SampleData.reconnectTab, label: "修正を依頼", text: "間隔は 5 秒から"),
    ])
  func answeringMovesToWorking(reply: Reply) async throws {
    let state = makeState(including: .plan)
    let waitingCount = state.agents.waiting.count
    let subject = Subject.tab(reply.tab)
    state.open(.detail(subject))
    try await state.choose(reply.label, for: subject, text: reply.text)
    #expect(state.path == [.detail(subject)])
    #expect(state.notice == Notice(text: "回答を送信しました"))
    #expect(try state.detail(subject).header.state == .working)
    #expect(state.agents.waiting.count == waitingCount - 1)
    #expect(state.agents.working.map(\.subject).contains(subject))
  }

  @Test(
    "2 件のうち 1 件に答えると、答えたほうだけが消え、残った問い合わせが、その場で出る",
    arguments: [
      (.request(SampleData.adapterRequest), SampleData.emitRequest),
      (.tab(SampleData.emitTab), SampleData.adapterRequest),
    ] as [(Subject, RequestRef)])
  func answeringOneShowsTheOther(subject: Subject, other: RequestRef) async throws {
    let state = makeState(including: .secondRequest)
    let working = state.agents.working
    let conversation = Subject.tab(SampleData.emitTab)
    state.open(.detail(subject))
    try await state.choose("今回のみ許可", for: subject)
    #expect(state.path == [.detail(conversation)])
    #expect(try state.request(of: conversation).0 == other)
    #expect(try state.detail(conversation).header.state == .waiting)
    let remaining = state.agents.waiting.filter { $0.title == "emit API の移行" }
    #expect(remaining.map(\.subject) == [.request(other)])
    #expect(state.agents.working == working)
  }

  @Test("ジョブの問い合わせに答えると、一覧へ戻り、その待ちが消える") func answeringJobRemovesIt() async throws {
    let state = makeState()
    let working = state.agents.working
    let subject = Subject.request(SampleData.jobRequest)
    state.open(.detail(subject))
    try await state.choose("今回のみ許可", for: subject)
    #expect(state.path.isEmpty)
    #expect(state.notice(on: nil) == Notice(text: "回答を送信しました"))
    #expect(state.agents.waiting.map(\.title) == ["deploy スクリプトの整理", "emit API の移行"])
    #expect(state.agents.working == working)
  }

  @Test("完了の会話に指示を送ると、その会話に残り、一覧へ戻った後も実行中のままになる") func instructingStartsWorking() async throws {
    let state = makeState()
    let subject = Subject.tab(SampleData.docsTab)
    state.show(.workspaces)
    state.open(.detail(subject))
    await state.instruct(SampleData.docsTab, "英語版も")
    #expect(state.path == [.detail(subject)])
    #expect(state.notice == Notice(text: "送信しました"))
    state.path = []
    #expect(state.root == .workspaces)
    let detail = try state.detail(subject)
    #expect(detail.header.state == .working)
    #expect(detail.body == .working(on: "英語版も", after: SampleTexts.docsResponse))
  }

  @Test("中断・指示・会話の開始に失敗すると、Mac のデータは変わらず、開いていた画面にとどまる")
  func failedOperationStaysOpen() async {
    let failure = Failure.unreachable(.noAnswer)
    let workspace = WorkspaceRef(mac: SampleData.macBookPro, id: SampleData.core.id)
    let request = SampleData.gatewayRequest
    let tab = SampleData.docsTab
    func check(
      _ kind: SampleMacs.Operation, _ route: Route, _ operation: AppState.Operation,
      _ attempt: (AppState) async -> Void
    ) async {
      let state = makeState(failingOnce: [kind: failure])
      let macs = state.macs.all
      state.path = [route]
      await attempt(state)
      #expect(state.failure(of: operation) == failure)
      #expect(state.macs.all == macs)
      #expect(state.path == [route])
      #expect(state.notice == nil)
    }
    await check(.answer, .detail(.request(request)), .answer(request)) { state in
      await state.choose(SampleTexts.interrupt, for: request)
    }
    await check(.instruct, .detail(.tab(tab)), .instruct(tab)) { state in
      await state.instruct(tab, "お願い")
    }
    await check(.start, .newConversation(workspace), .start(.new(in: workspace))) { state in
      state[opening: .new(in: workspace)].text = "直して"
      await state.start(.new(in: workspace), at: .folder, agent: "claude")
    }
  }

  @Test("始めた会話は、その場で開き、その workspace の最後のタブになる") func newConversationBecomesLastTab() async throws {
    let state = makeState()
    state.show(.workspaces)
    let workspace = WorkspaceRef(mac: SampleData.macMini, id: SampleData.core.id)
    state.openNewConversation(in: workspace)
    state[opening: .new(in: workspace)].text = "直して"
    await state.start(.new(in: workspace), at: .folder, agent: "harness")
    #expect(state[opening: .new(in: workspace)] == Opening())
    #expect(state.selectedMac?.id == SampleData.macMini)
    let row = try #require(state.sections.first { $0.id == workspace }?.rows.last)
    #expect(state.path == [.detail(row.id)])
    #expect(
      try state.detail(row.id).body
        == .content(.conversation(Conversation("直して").inProgress), .working))
    state.path = []
    #expect(state.root == .workspaces)
    #expect(row.title == "直して")
    #expect(row.agent == "claude")
    #expect(row.mark == .state(.working))
    #expect(row.note == .since(now))
    #expect(state.agents.working.first?.title == "直して")
  }

  @Test("Mac を登録すると、その Mac が選ばれ、解除すると、その Mac の項目が一覧から消える")
  func registeringAndUnregistering() async throws {
    let state = makeState()
    state.show(.workspaces)
    state.path = [.settings(), .addMac]
    try state.openRegistration(from: SampleData.registration.code)
    let registration = SampleData.registration
    #expect(state.path.last == .confirmMac(registration))
    #expect(await state.register(registration, deviceName: "iPhone") == nil)
    #expect(state.notice == Notice(text: "Mac Studio を登録しました"))
    #expect(state.path.isEmpty)
    #expect(state.selectedMac?.name == "Mac Studio")
    #expect(state.sections.map(\.name) == ["Home"])
    #expect(await state.register(registration, deviceName: "iPhone") == nil)
    #expect(state.macs.all.map(\.name) == ["MacBook Pro", "Mac mini", "Mac Studio"])
    await state.unregister(registration.macID)
    #expect(state.notice == Notice(text: "登録を解除しました"))
    #expect(state.selectedMac?.name == "MacBook Pro")
    await state.unregister(SampleData.macMini)
    #expect(state.agents.waiting.map(\.title) == ["deploy スクリプトの整理", "emit API の移行"])
    #expect(state.agents.waiting.allSatisfy { $0.mac == nil })
    await state.unregister(SampleData.macBookPro)
    #expect(state.selectedMac == nil)
    #expect(state.sections.isEmpty)
  }

  @Test(
    "iPhone の名前は、Mac が受け付ける形に整える",
    arguments: [
      ("  書斎の\u{200B}iPhone\n", "書斎のiPhone"), (" \t\u{2060}", ""),
      (String(repeating: "あ", count: 63) + " いう", String(repeating: "あ", count: 63)),
    ])
  func deviceName(text: String, name: String) {
    #expect(Registration.deviceName(text) == name)
  }

  @Test("登録に失敗すると、理由を返し、確認の画面にとどまる") func failedRegistration() async {
    let macs = SampleMacs(SampleData(now: now), registrationFailure: .expired)
    let state = AppState(macs: macs)
    let route = Route.confirmMac(SampleData.registration)
    state.path = [.settings(), .addMac, route]
    let failure = await state.register(SampleData.registration, deviceName: "iPhone")
    #expect(failure == .expired)
    #expect(state.path.last == route)
    #expect(state.notice == nil)
    #expect(state.macs.all.count == 2)
  }

  @Test("番号を確かめる画面を離れると、登録をやめる") func leavingEndsRegistration() async {
    let confirmation = Registration.Confirmation(number: "412903")
    let state = AppState(macs: SampleMacs(SampleData(now: now), confirming: confirmation))
    let route = Route.confirmMac(SampleData.registration)
    state.path = [.settings(), .addMac, route]
    let registering = Task {
      await state.register(SampleData.registration, deviceName: "iPhone")
    }
    await wait { state.macs.confirmation == confirmation }
    state.path.removeLast()
    #expect(state.macs.confirmation == nil)
    #expect(await registering.value != nil)
    #expect(state.macs.all.count == 2)
  }

  @Test("解除を iPhone に保存できなかったときは、登録を残して知らせ、もう一度解除できる") func unsavedUnregistration() async {
    let macs = HeldMacs(SampleData(now: now))
    let state = AppState(macs: macs)
    macs.canSave = false
    await state.unregister(SampleData.macMini)
    #expect(state.macs.all.map(\.name) == ["MacBook Pro", "Mac mini"])
    #expect(
      state.notice
        == Notice(
          text: "この iPhone に変更を保存できず、Mac mini の登録を解除できませんでした。空き容量を確認し、もう一度解除してください。",
          kind: .warning))
    macs.canSave = true
    await state.unregister(SampleData.macMini)
    #expect(state.macs.all.map(\.name) == ["MacBook Pro"])
    #expect(state.notice == Notice(text: "登録を解除しました"))
  }

  @Test("解除を確認できなかったときは、Mac でも解除する案内を、警告として出す") func unconfirmedUnregistration() async {
    let data = SampleData(now: now, isMacMiniOffline: true)
    let state = AppState(macs: SampleMacs(data))
    await state.unregister(SampleData.macMini)
    #expect(state.macs.all.map(\.name) == ["MacBook Pro"])
    #expect(
      state.notice
        == Notice(
          text: "登録を解除しました。Mac mini の Orbe の「登録済みのデバイス」でも解除してください。", kind: .warning))
  }
}
