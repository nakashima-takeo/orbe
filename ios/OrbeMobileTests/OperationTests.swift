import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct OperationTests {
  let now = Date()

  func makeState(
    including extra: SampleData.Extra? = nil, isMacMiniOffline: Bool = false,
    failingOnce: Set<SampleMacs.Operation> = []
  ) -> AppState {
    let data = SampleData(now: now, including: extra, isMacMiniOffline: isMacMiniOffline)
    let now = now
    return AppState(
      macs: SampleMacs(data, failingOnce: failingOnce, now: { now }),
      sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
  }

  func detail(_ subject: Subject, in state: AppState) throws -> Detail {
    try #require(Detail(subject, in: state.macs))
  }

  func request(of subject: Subject, in state: AppState) throws -> (RequestRef, RequestContent) {
    guard case .request(let ref, let content) = try detail(subject, in: state).body else {
      throw CocoaError(.featureUnsupported)
    }
    return (ref, content)
  }

  func choose(_ label: String, for subject: Subject, in state: AppState, text: String? = nil)
    throws -> Bool
  {
    let (ref, content) = try request(of: subject, in: state)
    let choices =
      switch content {
      case .questions(_, let choices): choices
      case .permission(let permission): permission.choices
      case .plan(_, let choices): choices
      }
    let choice = try #require(choices.first { $0.label == label })
    return state.choose(choice, for: ref, content, text: text)
  }

  @Test("ホームには、待ち・完了・実行中が並ぶ") func listsWaitingDoneAndWorking() {
    let agents = makeState().agents
    #expect(agents.waiting.map(\.title) == ["deploy スクリプトの整理", "emit API の移行", "依存パッケージの更新"])
    #expect(agents.waiting.map(\.isJob) == [false, false, true])
    #expect(agents.done.map(\.title) == ["ドキュメント更新", "CI のエラー修正"])
    #expect(agents.working.map(\.title) == ["renderer のテスト追加", "用語の統一", "夜間テストの失敗"])
    #expect(agents.waiting.map(\.mac) == ["MacBook Pro", "MacBook Pro", "Mac mini"])
  }

  @Test("質問に答えると、実行中に移り、開いた元の画面へ戻る") func answeringQuestionsReturnsToRoot() throws {
    let state = makeState()
    let subject = Subject.tab(SampleData.gatewayTab)
    state.open(.detail(subject))
    let (ref, content) = try request(of: subject, in: state)
    guard case .questions(let questions, _) = content else { return #expect(Bool(false)) }
    var draft = QuestionDraft(questions)
    #expect(draft.pick == .option("0"))
    draft.pick = .option("1")
    draft.move(to: 1)
    #expect(draft.isAnswered(at: 0))
    draft.pick = .freeText
    draft.freeText = "  "
    #expect(!draft.canAdvance)
    draft.freeText = "夜だけ消す"
    #expect(
      draft.answers == [
        QuestionAnswer(question: "0", value: .option("1")),
        QuestionAnswer(question: "1", value: .text("夜だけ消す")),
      ])
    state.submit(&draft, to: ref)
    #expect(state.path.isEmpty)
    #expect(state.notice == "回答を送信しました")
    #expect(state.agents.waiting.count == 2)
    #expect(state.agents.working.first?.title == "deploy スクリプトの整理")
    #expect(state.agents.working.first?.since == now)
    guard
      case .content(.conversation(let conversation), .working) = try detail(subject, in: state)
        .body
    else { return #expect(Bool(false)) }
    #expect(conversation == Conversation(prompt: "deploy スクリプトを整理して"))
  }

  @Test("送信に失敗しても、答えを残したまま再試行できる") func failedAnswerCanBeRetried() {
    let state = SampleScreen.fail.makeState()
    guard case .detail(_, var draft?) = state.path.first else { return #expect(Bool(false)) }
    #expect(draft.hasFailed)
    #expect(draft.isLast)
    #expect(state.notice == nil)
    #expect(state.agents.waiting.count == 3)
    state.submit(&draft, to: SampleData.gatewayRequest)
    #expect(!draft.hasFailed)
    #expect(state.notice == "回答を送信しました")
    #expect(state.path.isEmpty)
  }

  @Test(
    "許可の答えごとの知らせと、答えた後の一覧",
    arguments: [
      ("今回のみ許可", "許可しました"), ("常に許可（このプロジェクト）", "許可しました"), ("拒否", "拒否しました"),
    ])
  func answeringPermission(label: String, notice: String) throws {
    let state = makeState()
    #expect(try choose(label, for: .tab(SampleData.emitTab), in: state))
    #expect(state.notice == notice)
    #expect(state.agents.working.map(\.title).contains("emit API の移行"))
    #expect(try choose(label, for: .job(SampleData.jobRequest), in: state))
    #expect(state.agents.waiting.map(\.title) == ["deploy スクリプトの整理"])
    #expect(state.agents.working.count == 4)
  }

  @Test("質問の中断") func interruptingQuestions() throws {
    let state = makeState()
    #expect(try choose("中断", for: .tab(SampleData.gatewayTab), in: state))
    #expect(state.notice == "中断しました")
  }

  @Test("計画の承認と、修正の依頼") func answeringPlan() throws {
    var state = makeState(including: .plan)
    let subject = Subject.tab(SampleData.reconnectTab)
    #expect(try choose("承認（編集ごとに確認）", for: subject, in: state))
    #expect(state.notice == "承認しました")
    #expect(!state.agents.waiting.map(\.title).contains("自動再接続"))
    state = makeState(including: .plan)
    #expect(try choose("修正を依頼", for: subject, in: state, text: "間隔は 5 秒から"))
    #expect(state.notice == "送信しました")
    let (_, content) = try request(of: subject, in: makeState(including: .plan))
    guard case .plan(_, let choices) = content else { return #expect(Bool(false)) }
    #expect(choices.map(content.style) == [.primary, .secondary, .secondary])
  }

  @Test("Mac でだけ答えられる待ち") func requestAnswerableOnlyOnMac() throws {
    let state = makeState(including: .macOnlyRequest)
    #expect(state.agents.waiting[1].message == "MacBook Pro で回答してください")
    guard
      case .content(.screen, .answerOnMac(let text)) = try detail(
        .tab(SampleData.cellTab), in: state
      ).body
    else { return #expect(Bool(false)) }
    #expect(text == "MacBook Pro で回答してください")
  }

  @Test("指示を送ると、実行中になる") func instructingStartsWorking() throws {
    let state = makeState()
    state.show(.workspaces)
    state.open(.detail(.tab(SampleData.tocTab)))
    #expect(state.instruct(SampleData.tocTab, "英語版も"))
    #expect(state.root == .workspaces)
    #expect(state.notice == "送信しました")
    #expect(
      try detail(.tab(SampleData.tocTab), in: state).body
        == .content(.conversation(Conversation(prompt: "英語版も")), .working))
  }

  @Test("指示の送信に失敗すると、画面に残る") func failedInstructionStaysOpen() {
    let state = makeState(failingOnce: [.instruct])
    state.open(.detail(.tab(SampleData.docsTab)))
    #expect(!state.instruct(SampleData.docsTab, "お願い"))
    #expect(state.path.count == 1)
    #expect(state.notice == nil)
  }

  @Test("完了の会話から戻ると、休みになる") func leavingDoneConversationMarksItRead() {
    let state = makeState()
    state.open(.detail(.tab(SampleData.ciTab)))
    #expect(state.agents.done.count == 2)
    state.path.removeLast()
    #expect(state.agents.done.map(\.title) == ["ドキュメント更新"])
    let tab = state.macs.all[SampleData.macMini]?.contents?.tab(SampleData.ciTab.id)
    #expect(tab?.activity?.state == .idle)
    #expect(tab?.activity?.changedAt == now.addingTimeInterval(-480))
  }

  @Test("ワークスペースには、選んだ Mac のものが並ぶ") func listsWorkspacesOfSelectedMac() {
    let state = makeState()
    state.show(.workspaces)
    #expect(
      state.sections.map(\.name) == [
        "orbe-core", "api-gateway", "Home", "ghostty-fork", "api-docs", "notes",
      ])
    #expect(state.sections.allSatisfy { $0.mac == nil })
    state.select(SampleData.macMini)
    #expect(state.sections.map(\.name) == ["orbe-core", "orbe-remote-ios", "api-docs", "Home"])
    #expect(state.sections[2].tabs.isEmpty)
  }

  @Test("検索") func searching() {
    let state = makeState()
    state.show(.workspaces)
    state.query = "zzz"
    #expect(state.sections.isEmpty)
    state.query = " レート "
    #expect(state.sections.map(\.name) == ["api-gateway"])
    #expect(state.sections[0].tabs.map(\.title) == ["レート制限の調査"])
    state.query = "ci の"
    #expect(state.sections.map(\.mac) == ["Mac mini"])
    state.query = "~/DEV/ghostty"
    #expect(state.sections[0].tabs.count == 2)
    state.open(.detail(.tab(SampleData.rendererTab)))
    #expect(state.query.isEmpty)
    state.path.removeLast()
    state.query = "a"
    state.show(.agents)
    #expect(state.query.isEmpty)
  }

  @Test("新しい会話は、その workspace の最後のタブになる") func newConversationBecomesLastTab() throws {
    let state = makeState()
    state.show(.workspaces)
    let workspace = WorkspaceRef(mac: SampleData.macMini, id: SampleData.core.id)
    state.openNewConversation(in: workspace)
    #expect(state.start(in: workspace, agent: "harness", prompt: "直して"))
    #expect(state.selectedMac?.id == SampleData.macMini)
    #expect(state.root == .workspaces)
    let row = try #require(state.sections.first { $0.id == workspace }?.tabs.last)
    #expect(row.title == "直して")
    #expect(row.activity == Mac.Activity(agent: "claude", state: .working, changedAt: now))
    #expect(state.agents.working.first?.title == "直して")
  }

  @Test("Mac の登録と解除") func registeringAndUnregistering() {
    let state = makeState()
    state.show(.workspaces)
    let registration = state.macs.scannedRegistration
    state.path = [.settings(), .addMac, .confirmMac(registration)]
    #expect(state.register(registration, deviceName: "iPhone"))
    #expect(state.notice == "Mac Studio を登録しました")
    #expect(state.path.isEmpty)
    #expect(state.selectedMac?.name == "Mac Studio")
    #expect(state.sections.map(\.name) == ["Home"])
    state.unregister(registration.macID)
    #expect(state.notice == "登録を解除しました")
    #expect(state.selectedMac?.name == "MacBook Pro")
    state.unregister(SampleData.macMini)
    #expect(state.agents.waiting.map(\.title) == ["deploy スクリプトの整理", "emit API の移行"])
    #expect(state.agents.waiting.allSatisfy { $0.mac == nil })
    state.unregister(SampleData.macBookPro)
    #expect(state.selectedMac == nil)
    #expect(state.sections.isEmpty)
  }

  @Test("登録に失敗すると、確認の画面に残る") func failedRegistrationStaysOpen() {
    let state = SampleScreen.refused.makeState()
    #expect(
      state.path.last == .confirmMac(state.macs.scannedRegistration, hasFailed: true))
    #expect(state.macs.all.count == 2)
    #expect(state.register(state.macs.scannedRegistration, deviceName: "iPhone"))
    #expect(state.macs.all.count == 3)
  }

  @Test("接続できない Mac の項目は出ない") func hidesContentsOfUnreachableMac() {
    let state = makeState(isMacMiniOffline: true)
    #expect(state.agents.waiting.count == 2)
    #expect(state.agents.waiting.allSatisfy { $0.mac == "MacBook Pro" })
    state.select(SampleData.macMini)
    #expect(state.sections.isEmpty)
  }

  @Test("すべての画面が、見本のデータで開く", arguments: SampleScreen.allCases) func everyScreenHasContent(
    screen: SampleScreen
  ) {
    let state = screen.makeState()
    for case .detail(let subject, _) in state.path {
      #expect(Detail(subject, in: state.macs) != nil)
    }
    let isRoot = [.list, .offline, .spaces].contains(screen)
    #expect(state.path.isEmpty == isRoot)
  }
}
