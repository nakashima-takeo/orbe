import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct RetryTests {
  let macs: HeldMacs
  let state: AppState
  let issue = SampleData.lostInstruction
  let workspace = WorkspaceRef(mac: SampleData.macBookPro, id: SampleData.core.id)
  let start = StartRef(mac: SampleData.macBookPro, id: UUID())
  var target: Opening.Target { .retry(start, in: workspace) }

  init() {
    macs = HeldMacs(SampleData(now: Date()))
    state = AppState(macs: macs)
    list(.failed)
    state.path = [.detail(.start(start))]
  }

  func list(
    _ startState: Mac.Start.State, in workspace: UUID = SampleData.core.id,
    message: String? = "理由", name: String? = "消えた Issue"
  ) {
    macs.sample.update(start.mac) { contents in
      contents.starts = [
        Mac.Start(
          id: start.id, workspaceID: workspace, agent: "codex", state: startState, number: 9,
          name: name, message: message)
      ]
    }
  }

  func send(_ source: WorktreeSource.ID?) {
    macs.startContent = .loaded(.init(prompt: issue.prompt ?? "", source: source))
  }

  @Test(
    "送信した候補は、手元の候補から探し、無ければ、一覧の行の番号と名前で示す",
    arguments: [
      (nil, .folder), ("new", .newBranch("new")),
      ("issue:147", .source(SampleData.lostInstruction)),
      ("issue:9", .sent("issue:9", number: 9, name: "消えた Issue")),
    ] as [(String?, StartPlace)])
  func restoresPlace(source: String?, place: StartPlace) {
    send(source)
    #expect(
      state[opening: target] == Opening(text: issue.prompt ?? "", agent: "codex", place: place))
    #expect(state.worktree(for: target).place == place)
    let next = SampleData.worktreeSources[.issue].items[0]
    state[opening: target].choose(.source(next))
    let isKnown = place == .source(issue)
    #expect(state[opening: target].text == (isKnown ? next.prompt : issue.prompt))
  }

  @Test("送信した文を読み取るまでは送信できず、読み取れなければ、書き直して送信でき、後から読めても上書きしない") func rewritesUnreadableText() {
    macs.startContent = .loading
    #expect(state.isReading(target))
    #expect(state.worktree(for: target).place == nil)
    #expect(state.reason(for: start) == "理由")
    macs.startContent = .failed
    #expect(!state.isReading(target))
    #expect(state[opening: target] == Opening(agent: "codex"))
    #expect(state.worktree(for: target).place == .newBranch("new"))
    #expect(state.reason(for: start) == "理由\n送信した文を読み取れませんでした。もう一度入力してください。")
    state[opening: target].text = "書き直し"
    send("new")
    #expect(state[opening: target].text == "書き直し")
    macs.startContent = .loading
    #expect(!state.isReading(target))
  }

  @Test("手元の候補を読み取るまでは、始める場所を決めず、閉じられた workspace では、待たずに、送信した文を出す") func waitsForSources() {
    let closed = UUID()
    macs.sources = .loading
    send(issue.id)
    #expect(state.isReading(target))
    #expect(state.worktree(for: target).place == nil)
    list(.failed, in: closed)
    let closedTarget = Opening.Target.retry(start, in: WorkspaceRef(mac: start.mac, id: closed))
    #expect(!state.isReading(closedTarget))
    #expect(state[opening: closedTarget].text == issue.prompt)
  }

  @Test("直した文は、送信に失敗して画面を離れても残り、そのまま送ると、同じ ID で送る") func keepsRevisedText() async {
    send("new")
    state[opening: target].text = "直し方を変えて"
    for _ in 1...2 {
      await macs.finish(
        Task { await state.start(target, at: .newBranch("new"), agent: "claude") }, with: .unlisted)
      state.path = []
      state.open(.detail(.start(start)))
      #expect(state[opening: target].text == "直し方を変えて")
    }
    #expect(Set(macs.attempts).count == 1)
  }

  @Test("送信し直すと、新しい ID で送り、Mac が受け取ったときだけ、元の行を消す", arguments: [nil, .unlisted] as [Failure?])
  func retries(failure: Failure?) async throws {
    macs.listsStarts = true
    send("new")
    await macs.finish(
      Task { await state.start(target, at: .newBranch("new"), agent: "claude") }, with: failure)
    let attempt = try #require(macs.attempts.last)
    #expect(attempt != start.id)
    let (sent, kept) = (Subject.start(StartRef(mac: start.mac, id: attempt)), Subject.start(start))
    #expect(state.path == [.detail(failure == nil ? sent : kept)])
    #expect(
      state.macs.all[start.mac]?.contents?.starts.map(\.id) == [failure == nil ? attempt : start.id]
    )
    #expect(state.failure(of: .start(target)) == failure)
    #expect(state[opening: .new(in: workspace)] == Opening())
  }

  @Test("中断は、応答が返っても、行が失敗に変わるまで中断中とし、中断できなければ、もう一度押せる") func cancels() async {
    list(.starting)
    func cancel(with failure: Failure? = nil) async {
      await macs.finish(Task { await state.cancel(start) }, with: failure)
    }
    await cancel(with: .noResponse)
    #expect(state.failure(of: .cancel(start)) == .noResponse)
    #expect(!state.isInProgress(.cancel(start)))
    macs.cancelResult = .notCancelled
    await cancel()
    #expect(!state.isInProgress(.cancel(start)))
    macs.cancelResult = .cancelled
    await cancel()
    #expect(state.isInProgress(.cancel(start)))
    #expect(state.path == [.detail(.start(start))])
  }

  @Test("削除すると、タブが残っていれば、その場で会話の画面に替わり、無ければ、一覧に戻る", arguments: [false, true])
  func dismisses(hasTab: Bool) async throws {
    let tab = Mac.Tab(id: 100, workspaceID: SampleData.core.id, title: "zsh", startID: start.id)
    if hasTab { macs.sample.update(start.mac) { $0.tabs.append(tab) } }
    #expect(state.macs.all.tab(shownBy: .start(start)) == nil)
    await state.dismiss(start)
    #expect(state.path == [.detail(.start(start))])
    #expect(state.hasGone(.start(start)) == !hasTab)
    #expect((state.macs.all.tab(shownBy: .start(start)) != nil) == hasTab)
  }

  @Test("始まらなかった理由に、送信し直す前に確かめることと、送信できない理由を添える") func reasons() {
    let (closed, unfinished) = (UUID(), "作成途中の worktree が残っていることがあります。")
    let uncertain = "会話が始まったかを確認できません。"
    let check = "会話を確認し、始まっていなければ、もう一度送信してください。"
    let cannotSend = "ワークスペースが閉じられているため、送信できません。"
    let crash = "MacBook Pro の Orbe が途中で終了しました。"
    send("new")
    list(.unknown, message: nil)
    #expect(state.reason(for: start) == crash + uncertain + check + unfinished)
    send(nil)
    #expect(state.reason(for: start) == crash + uncertain + check)
    list(.notStarted, message: nil)
    #expect(state.reason(for: start) == uncertain + check)
    list(.notStarted)
    #expect(state.reason(for: start) == "理由\n" + uncertain + check)
    list(.unknown, in: closed, message: nil)
    #expect(state.reason(for: start) == crash + uncertain + "\n" + cannotSend)
    list(.failed, in: closed)
    macs.startContent = .failed
    #expect(state.reason(for: start) == "理由\n送信した文を読み取れませんでした。\n" + cannotSend)
  }
}
