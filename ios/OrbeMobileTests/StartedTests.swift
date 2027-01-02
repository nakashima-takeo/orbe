import Foundation
import Testing
import UserNotifications

@testable import OrbeMobile

@MainActor struct StartedTests {
  let macs: HeldMacs
  let state: AppState
  let mac = SampleData.macBookPro
  let workspace = WorkspaceRef(mac: SampleData.macBookPro, id: SampleData.core.id)
  let start = StartRef(mac: SampleData.macBookPro, id: UUID())
  let tab = TabRef(mac: SampleData.macBookPro, id: 100)

  init() {
    macs = HeldMacs(SampleData(now: Date()))
    state = AppState(macs: macs)
    state.show(.workspaces)
  }

  func list(
    _ startState: Mac.Start.State?, in workspace: UUID = SampleData.core.id,
    message: String? = nil
  ) {
    macs.sample.update(mac) { contents in
      contents.starts.removeAll { $0.id == start.id }
      guard let startState else { return }
      contents.starts.append(
        Mac.Start(
          id: start.id, workspaceID: workspace, agent: "claude", state: startState, number: 147,
          name: "指示が失われる", message: message))
    }
  }

  func openTab(_ change: (inout Mac.Tab) -> Void = { _ in }) {
    var row = Mac.Tab(
      id: tab.id, workspaceID: SampleData.core.id, title: "~/dev/orbe", startID: start.id)
    change(&row)
    macs.sample.update(mac) { contents in
      contents.tabs.removeAll { $0.id == tab.id }
      contents.tabs.append(row)
    }
  }

  var rows: [WorkspaceSection.Row] {
    let known = Set(SampleData(now: Date()).macs[0].contents?.tabs.map(\.id) ?? [])
    return state.sections.flatMap(\.rows).filter { row in
      if case .tab(let ref) = row.id { !known.contains(ref.id) } else { true }
    }
  }

  @Test("Mac が受け取ると、始まるのを待たずに作成中の画面に替え、同じ workspace で次の会話を始められる") func releasesDraftOnReceipt()
    async throws
  {
    macs.listsStarts = true
    for text in ["直して", "調べて"] {
      state.openNewConversation(in: workspace)
      state[opening: .new(in: workspace)].text = text
      await macs.finish(
        Task { await state.start(.new(in: workspace), at: .folder, agent: "claude") })
      let started = Subject.start(StartRef(mac: mac, id: try #require(macs.attempts.last)))
      #expect(state.path == [.detail(started)])
      #expect(state[opening: .new(in: workspace)] == Opening())
      let detail = try state.detail(started)
      #expect(detail.header.title == text)
      guard case .start(let start) = detail.body else { throw NotRequest(body: detail.body) }
      #expect(start.state == .starting)
      state.path = []
    }
    #expect(Set(macs.attempts).count == 2)
    #expect(rows.map(\.title) == ["直して", "調べて"])
    #expect(rows.allSatisfy { $0.note == .status("作成中") && $0.mark == .state(.working) })
  }

  @Test("作成中の画面は、タブが開くと、同じ画面のまま会話に替わり、行もタブも無くなると、一覧に戻る") func followsStart() throws {
    let subject = Subject.start(start)
    list(.starting)
    state.open(.detail(subject))
    show(subject)
    #expect(!state.hasGone(subject))
    openTab { $0.activity = Mac.Activity(state: .working, changedAt: Date()) }
    list(nil)
    #expect(show(subject)?.header.title == "~/dev/orbe")
    #expect(state.isOpen(.tab(tab)))
    macs.sample.closeTab(tab)
    #expect(!state.hasGone(subject), "会話を開いている間に閉じられても、一覧へ戻らない")
    #expect(show(subject)?.header.state == nil)

    state.open(.detail(subject))
    list(.starting)
    let creating = show(subject)
    list(nil)
    #expect(state.hasGone(subject))
    #expect(show(subject) == creating, "一覧へ戻るまで、表示を替えない")
  }

  @Test("始めた会話の画面を離れると、完了を既読にする") func marksLeftConversation() {
    openTab { $0.activity = Mac.Activity(state: .done(message: nil), changedAt: Date()) }
    state.open(.detail(.start(start)))
    state.path = []
    #expect(state.macs.all.tab(tab)?.activity?.state == .idle)
  }

  @Test(
    "同じ開始の行とタブは 1 つにまとめ、失敗だけは、タブがあっても失敗として見せる",
    arguments: [
      ((.starting, nil), .terminal(isShell: false)),
      ((.notStarted, nil), .warning), ((.notStarted, .idle), .warning),
      ((.unknown, nil), .warning), ((.notStarted, .working), .state(.working)),
      ((.unknown, .waiting), .state(.waiting)),
    ] as [((Mac.Start.State, Mac.AgentState?), WorkspaceSection.Row.Mark)])
  func listsOnce(
    states: (start: Mac.Start.State, tab: Mac.AgentState?), mark: WorkspaceSection.Row.Mark
  ) {
    let tabState = states.tab
    list(states.start)
    openTab { row in
      row.activity = tabState.map { Mac.Activity(state: $0, changedAt: Date()) }
    }
    #expect(rows.map(\.mark) == [mark])
    #expect(rows.map(\.title) == [tabState == nil ? "#147 指示が失われる" : "~/dev/orbe"])
    #expect(rows.map(\.agent) == [tabState == nil ? "claude" : nil])
    list(.failed)
    #expect(rows.map(\.note) == [.status("失敗")])
    #expect(rows.map(\.title) == ["#147 指示が失われる"])
    #expect(state.macs.all.tab(shownBy: .start(start)) == nil)
    macs.sample.closeTab(tab)
    list(states.start)
    #expect(rows.map(\.note) == [.status(states.start == .starting ? "作成中" : "不明")])
  }

  @Test("workspace が閉じられていた会話は、一覧の最後に出し、題で検索できる") func listsStartOfClosedWorkspace() {
    list(.failed, in: UUID())
    #expect(state.sections.last?.isClosed == true)
    #expect(state.sections.last?.rows.map(\.title) == ["#147 指示が失われる"])
    state.query = "#147"
    #expect(state.sections.map(\.isClosed) == [true])
    state.query = "zzz"
    #expect(state.sections.isEmpty)
  }

  @Test(
    "始まったことを確かめられていないタブには、動き出すまで、Mac での確認を案内する",
    arguments: [.notStarted, .unknown] as [Mac.Start.State])
  func guidesToMac(startState: Mac.Start.State) throws {
    let footer = Detail.Footer.status(
      "まだ動き出していません。MacBook Pro で確認してください。", dismissing: start)
    func body() throws -> Detail.Body { try state.detail(.start(start)).body }
    list(startState, message: "フォルダーが信頼されていません。")
    openTab()
    #expect(try body() == .content(.message("内容を読み取れませんでした。"), footer), "端末の文字を読む")
    openTab { $0.kind = .harness }
    #expect(try body() == .content(.message("フォルダーが信頼されていません。"), footer))
    openTab { $0.isDormant = true }
    #expect(
      try body()
        == .content(.message("休眠中です。MacBook Pro で開くと、画面の文字が表示されます。"), footer))
    openTab { row in
      row.acceptsInstruction = true
      row.kind = .harness
    }
    let note = "前の指示は、まだ動き出していません。後から動き出すことがあるため、MacBook Pro で確認してから送信してください。"
    #expect(
      try body()
        == .content(.message("フォルダーが信頼されていません。"), .reply(tab, note: note, dismissing: start)))
    openTab { row in
      row.agent = "claude"
      row.activity = Mac.Activity(state: .working, changedAt: Date())
    }
    guard case .content(_, .working) = try body() else { throw NotRequest(body: try body()) }
  }

  @Test(
    "時刻のないハーネス開始行は、休眠復元では警告を保ち、アイドルまたはジョブ使用中で解除する",
    arguments: [.notStarted, .unknown] as [Mac.Start.State])
  func clearsUntimedHarnessStartWhenIdleOrHeldByJob(startState: Mac.Start.State) throws {
    list(startState, message: "フォルダーが信頼されていません。")
    openTab { row in
      row.kind = .harness
      row.isDormant = true
      row.acceptsInstruction = true
    }
    #expect(rows.map(\.mark) == [.warning])

    openTab { row in
      row.kind = .harness
      row.activity = Mac.Activity(state: .idle, changedAt: Date())
    }
    #expect(rows.map(\.mark) == [.state(.idle)])
    #expect(
      try state.detail(.start(start)).body
        == .content(.message("会話の記録がありません。"), .status("現在、指示を受け付けていません")))

    openTab { row in
      row.kind = .harness
      row.isHeldByJob = true
    }
    #expect(rows.map(\.mark) == [.terminal(isShell: false)])
    guard
      case .content(_, .status("ジョブが使用中です", dismissing: nil)) =
        try state.detail(.start(start)).body
    else {
      Issue.record("ジョブ使用中の表示になりません")
      return
    }
  }

  @Test("ハーネス初回接続失敗の failed 行を持つ未読タブはエージェント一覧からも失敗画面へ統一し、別試行ではタブを開く")
  func unifiesFailedHarnessStartInAgentList() async throws {
    let at = Date(timeIntervalSince1970: 5)
    macs.sample.update(mac) { contents in
      contents.starts.append(
        Mac.Start(
          id: start.id, workspaceID: SampleData.core.id, agent: "harness", state: .failed,
          number: 147, name: "指示が失われる", message: "アダプタが見つかりません。", stateChangedAt: at))
    }
    openTab { row in
      row.kind = .harness
      row.agent = "claude"
      row.activity = Mac.Activity(state: .done(message: "接続に失敗しました"), changedAt: at)
      row.acceptsInstruction = false
    }

    let doneRow = try #require(state.agents.done.first { $0.subject == .start(start) })
    #expect(doneRow.title == "#147 指示が失われる")
    #expect(doneRow.agent == "harness")
    #expect(doneRow.message == "アダプタが見つかりません。")
    #expect(rows.map(\.id) == [.start(start)])
    #expect(!state.agents.done.contains { $0.subject == .tab(tab) })

    openTab { row in
      row.kind = .harness
      row.agent = "claude"
      row.activity = Mac.Activity(
        state: .done(message: "接続に失敗しました"), changedAt: Date(timeIntervalSince1970: 6))
      row.acceptsInstruction = false
    }
    #expect(state.agents.done.contains { $0.subject == .tab(tab) })
    #expect(!state.agents.done.contains { $0.subject == .start(start) })

    openTab { row in
      row.kind = .harness
      row.agent = "claude"
      row.activity = Mac.Activity(state: .done(message: "接続に失敗しました"), changedAt: at)
      row.acceptsInstruction = false
    }
    await state.dismiss(start)
    #expect(!state.agents.done.contains { $0.subject == .start(start) })
    #expect(!state.agents.done.contains { $0.subject == .tab(tab) })
  }

  @discardableResult private func show(_ subject: Subject) -> Detail? {
    let detail = state.shownDetail(of: subject)
    state.shown = detail.map { (subject, $0) }
    return detail
  }
}

extension StartedTests {
  @Test("時刻のない failed 行は別試行の未読 done タブと統合せず、削除でも未読を消さない")
  func doesNotUnifyUntimedFailedStartWithUnreadDone() async throws {
    let at = Date(timeIntervalSince1970: 5)
    list(.failed, message: "取り消しました。")
    openTab { row in
      row.kind = .harness
      row.agent = "claude"
      row.activity = Mac.Activity(state: .done(message: "接続に失敗しました"), changedAt: at)
      row.acceptsInstruction = false
    }

    let doneRow = try #require(state.agents.done.first { $0.subject == .tab(tab) })
    #expect(doneRow.title == "~/dev/orbe")
    #expect(doneRow.message == "接続に失敗しました")
    #expect(!state.agents.done.contains { $0.subject == .start(start) })

    await state.dismiss(start)
    #expect(state.macs.all.start(start) == nil)
    #expect(state.macs.all.tab(tab)?.activity?.state == .done(message: "接続に失敗しました"))
    #expect(state.agents.done.contains { $0.subject == .tab(tab) })
  }

  @Test("接続中のハーネスタブをエージェント一覧から開いた後に失敗すると失敗画面へ移り、離脱時に未読を既読にして行は残す")
  func transitionsFromConnectingHarnessWorkingRowToFailedStart() async throws {
    let at = Date(timeIntervalSince1970: 5)
    macs.sample.update(mac) { contents in
      contents.starts.append(
        Mac.Start(
          id: start.id, workspaceID: SampleData.core.id, agent: "harness", state: .starting,
          number: 147, name: "指示が失われる"))
    }
    openTab { row in
      row.kind = .harness
      row.agent = "claude"
      row.activity = Mac.Activity(state: .working, changedAt: Date(timeIntervalSince1970: 4))
      row.acceptsInstruction = false
    }

    let workingRow = try #require(state.agents.working.first { $0.subject == .start(start) })
    #expect(!state.agents.working.contains { $0.subject == .tab(tab) })
    state.open(.detail(workingRow.subject))
    guard case .content(_, .working) = show(workingRow.subject)?.body else {
      Issue.record("接続中の実行画面になりません")
      return
    }

    macs.sample.update(mac) { contents in
      contents.starts = [
        Mac.Start(
          id: start.id, workspaceID: SampleData.core.id, agent: "harness", state: .failed,
          number: 147, name: "指示が失われる", message: "アダプタが見つかりません。", stateChangedAt: at)
      ]
    }
    openTab { row in
      row.kind = .harness
      row.agent = "claude"
      row.activity = Mac.Activity(state: .done(message: "接続に失敗しました"), changedAt: at)
      row.acceptsInstruction = false
    }

    let failedDetail = try #require(show(workingRow.subject))
    guard case .start(let failedStart) = failedDetail.body else {
      Issue.record("失敗画面へ切り替わりません")
      return
    }
    #expect(failedStart.state == .failed)
    #expect(failedDetail.completionAt == at)
    #expect(
      state.presentationOptions(for: PushTarget(mac: mac, event: .done(tab.id, at: at)))
        == [.list, .sound])
    #expect(
      state.presentationOptions(for: PushTarget(mac: mac, event: .done(tab.id)))
        == [.list, .sound])

    state.path = []
    #expect(state.macs.all.tab(tab)?.activity == nil)
    #expect(!state.agents.done.contains { $0.subject == .start(start) })
    #expect(!state.agents.done.contains { $0.subject == .tab(tab) })
    #expect(rows.map(\.id) == [.start(start)])
  }

  @Test("not_started の開始行を削除するときも、同一時刻の未読ハーネス初回接続失敗だけを解除し、別試行・時刻なし・unknown は残す")
  func dismissesNotStartedUnreadHarnessFailureOnlyWhenTimestampMatches() async {
    let at = Date(timeIntervalSince1970: 5)
    let otherAt = Date(timeIntervalSince1970: 6)
    func setup(
      startState: Mac.Start.State, startAt: Date?, tabAt: Date
    ) {
      macs.sample.update(mac) { contents in
        contents.starts = [
          Mac.Start(
            id: start.id, workspaceID: SampleData.core.id, agent: "harness", state: startState,
            number: 147, name: "指示が失われる", message: "信頼していないリポジトリです。",
            stateChangedAt: startAt)
        ]
      }
      openTab { row in
        row.kind = .harness
        row.agent = "claude"
        row.activity = Mac.Activity(state: .done(message: "接続に失敗しました"), changedAt: tabAt)
        row.acceptsInstruction = false
      }
    }

    setup(startState: .notStarted, startAt: at, tabAt: at)
    await state.dismiss(start)
    #expect(state.macs.all.start(start) == nil)
    #expect(state.macs.all.tab(tab)?.activity == nil)

    for (startState, startAt, tabAt) in [
      (Mac.Start.State.notStarted, at as Date?, otherAt),
      (.notStarted, nil, at),
      (.unknown, at, at),
    ] {
      setup(startState: startState, startAt: startAt, tabAt: tabAt)
      await state.dismiss(start)
      #expect(state.macs.all.start(start) == nil)
      #expect(state.macs.all.tab(tab)?.activity?.changedAt == tabAt)
    }
  }

  @Test("開始行のない未接続ハーネスタブの画面を離れると、未読の接続失敗状態を消去する")
  func marksLeftUnconnectedHarnessTab() {
    openTab { row in
      row.startID = nil
      row.kind = .harness
      row.agent = "claude"
      row.activity = Mac.Activity(state: .done(message: "接続に失敗しました"), changedAt: Date())
      row.acceptsInstruction = false
    }
    state.open(.detail(.tab(tab)))
    state.path = []
    #expect(state.macs.all.tab(tab)?.activity == nil)
  }
}
