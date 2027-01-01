import Foundation
import Testing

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
    let footer = Detail.Footer.status(
      "まだ動き出していません。MacBook Pro で確認してください。", dismissing: start)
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
    #expect(try state.detail(.start(start)).body != .content(.message("フォルダーが信頼されていません。"), footer))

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

  @discardableResult private func show(_ subject: Subject) -> Detail? {
    let detail = state.shownDetail(of: subject)
    state.shown = detail.map { (subject, $0) }
    return detail
  }
}
