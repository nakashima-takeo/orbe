import Testing

@testable import OrbeMobile

@MainActor struct OpeningTests {
  let workspace = WorkspaceRef(mac: SampleData.macBookPro, id: SampleData.core.id)
  let issue = SampleData.lostInstruction
  let branch = SampleData.worktreeSources[.branch].items[0]

  @Test(
    "どこで始まるかは、選んだものか、手元の候補から決め、読み取れていない間は決めない",
    arguments: [
      (.loading, .choice(.loading)),
      (.failed, .choice(.failed)),
      (.loaded(SampleData.worktreeSources), .choice(.loaded(.newBranch("new")))),
      (
        .loaded(WorktreeSources(groups: SampleData.worktreeSources.groups)),
        .choice(.loaded(.folder))
      ),
      (
        .loaded(WorktreeSources(groups: [.branch: .init(message: "git リポジトリを解決できませんでした")])),
        .unavailable
      ),
    ] as [(Loading<WorktreeSources>, Opening.Worktree)])
  func decidesPlace(sources: Loading<WorktreeSources>, worktree: Opening.Worktree) {
    var opening = Opening()
    #expect(opening.worktree(from: sources) == worktree)
    opening.choose(.source(issue))
    #expect(opening.worktree(from: sources) == .choice(.loaded(.source(issue))))
  }

  @Test("候補を選んで始められない Mac では、候補を選んでいても、フォルダーで始める") func olderMac() {
    var data = SampleData(now: .now)
    data.macs[0].offersWorktrees = false
    let state = AppState(macs: SampleMacs(data))
    state[opening: .new(in: workspace)].choose(.source(issue))
    #expect(state.worktree(for: .new(in: workspace)) == .unavailable)
    #expect(state.worktree(for: .new(in: workspace)).place == .folder)
  }

  @Test("候補を選び直すと、手を加えていない下書きだけを、選んだ候補の下書きに替える") func replacesOnlyUntouchedPrompt() {
    let next = SampleData.worktreeSources[.issue].items[0]
    var opening = Opening()
    opening.choose(.source(issue))
    #expect(opening.text == issue.prompt)
    opening.choose(.source(next))
    #expect(opening.text == next.prompt)
    opening.choose(.source(branch))
    #expect(opening.text.isEmpty)
    opening.choose(.source(issue))
    opening.text += "テストも"
    opening.choose(.folder)
    opening.choose(.source(next))
    #expect(opening.text == (issue.prompt ?? "") + "テストも")
  }

  @Test("候補の画面で選ぶと、新しい会話の画面に戻り、続けて押しても選び直さない") func choosesOnce() {
    let state = AppState.sample()
    state.open(.newConversation(workspace))
    state.open(.worktreeSources(.new(in: workspace)))
    state.choose(.source(issue), for: .new(in: workspace))
    state.choose(.folder, for: .new(in: workspace))
    #expect(state.path == [.newConversation(workspace)])
    #expect(state.worktree(for: .new(in: workspace)).place == .source(issue))
  }

  @Test(
    "候補が無いことは、最新を読み終え、取れない理由も無いときだけ示す",
    arguments: [
      (.loading, ([.loading], [.loading])),
      (
        .loaded(WorktreeSources()),
        ([.status("open な Issue はありません")], [.status("一致する項目がありません")])
      ),
      (
        .loaded(WorktreeSources(groups: [.issue: .init(message: "理由")])),
        (
          [.reason("理由", of: .issue)],
          [.status("一致する項目がありません"), .heading(.issue), .reason("理由", of: .issue)]
        )
      ),
      (.failed, ([], [.status("更新に失敗")])),
    ] as [(Loading<WorktreeSources>, ([WorktreeSourceList.Row], [WorktreeSourceList.Row]))])
  func statesNothingOnlyWhenKnown(
    latest: Loading<WorktreeSources>,
    rows: (all: [WorktreeSourceList.Row], found: [WorktreeSourceList.Row])
  ) {
    let list = WorktreeSourceList(local: .loaded(WorktreeSources(newBranch: "new")), latest: latest)
    #expect(list.newBranch == "new")
    #expect(list.rows(of: .issue) == rows.all)
    #expect(list.rows(matching: "a") == rows.found)
  }

  @Test("検索は、番号と名前の一部で探し、番号が一致したものを先頭に出す") func search() {
    func source(_ id: String, _ kind: WorktreeSource.Kind, _ number: Int?, _ title: String)
      -> WorktreeSource
    {
      WorktreeSource(id: id, kind: kind, number: number, title: title)
    }
    let sources = WorktreeSources(groups: [
      .branch: .init(items: [source("a", .branch, nil, "Fix/14")]),
      .issue: .init(items: [source("b", .issue, 147, "直す"), source("c", .issue, 5, "FIX")]),
      .pullRequest: .init(items: [
        source("d", .pullRequest, 140, "足す"), source("e", .pullRequest, 14, "消す"),
      ]),
    ])
    func found(_ word: String) -> [String] { sources.search(word).flatMap(\.group.items).map(\.id) }
    #expect(found("14") == ["e", "d", "a", "b"])
    #expect(found("#14") == ["e", "d", "b"])
    #expect(found("fix") == ["a", "c"])
  }
}
