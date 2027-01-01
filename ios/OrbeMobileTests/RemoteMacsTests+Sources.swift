import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

extension RemoteMacsTests {
  private var workspace: WorkspaceRef {
    WorkspaceRef(mac: mac.id, id: RemoteState.Workspace.sample.id)
  }

  @Test("手元の候補と最新の候補を別々に読み、最新は、読むのをやめると捨てる") func keepsLatestSourcesOnlyWhileReading() async throws
  {
    let link = FakeLink(mac)
    link.canStartFromSources = true
    let branch = StartSources.Branch(id: "branch:fix", title: "fix", hasWorktree: true)
    let issue = StartSources.Item(
      id: "issue:7", number: 7, title: "直す", hasWorktree: true, prompt: "直してください")
    link.sources[false] = StartSources(newBranch: .init(id: "new"))
    link.sources[true] = StartSources(
      branches: .init(items: [branch]), issues: .init(items: [issue], message: "理由"))
    let macs = try makeMacs(link)
    #expect(macs.all[0].offersWorktrees)
    await macs.read(.worktreeSources(workspace))
    #expect(macs.latestWorktreeSources(in: workspace) == .loading)
    let reading = Task { await macs.keepReading(.latestWorktreeSources(workspace)) }
    await wait { macs.latestWorktreeSources(in: workspace) != .loading }
    let worktreeBranch = WorktreeSource(
      id: "branch:fix", kind: .branch, title: "fix", hasWorktree: true)
    let worktreeIssue = WorktreeSource(
      id: "issue:7", kind: .issue, number: 7, title: "直す", hasWorktree: true, prompt: "直してください")
    #expect(
      macs.latestWorktreeSources(in: workspace)
        == .loaded(
          WorktreeSources(groups: [
            .branch: .init(items: [worktreeBranch]),
            .issue: .init(items: [worktreeIssue], message: "理由"), .pullRequest: .init(),
          ])))
    reading.cancel()
    await reading.value
    #expect(macs.latestWorktreeSources(in: workspace) == .loading)
    #expect(
      macs.worktreeSources(in: workspace)
        == .loaded(
          WorktreeSources(
            newBranch: "new", groups: [.branch: .init(), .issue: .init(), .pullRequest: .init()])))
  }

  @Test("候補を選んで始められない Mac には、候補を問い合わせない") func doesNotAskOlderMac() async throws {
    let link = FakeLink(mac)
    link.sources[false] = StartSources(newBranch: .init(id: "new"))
    let macs = try makeMacs(link)
    #expect(!macs.all[0].offersWorktrees)
    await macs.read(.worktreeSources(workspace))
    #expect(macs.worktreeSources(in: workspace) == .loading)
  }

  @Test(
    "会話の開始には、始める場所として画面に出ているものを渡す",
    arguments: [
      (.folder, nil), (.newBranch("new"), "new"),
      (.source(WorktreeSource(id: "issue:7", kind: .issue, title: "直す")), "issue:7"),
      (.sent("issue:9", number: 9, name: "消えた Issue"), "issue:9"),
    ] as [(StartPlace, String?)])
  func sendsPlace(place: StartPlace, source: String?) async throws {
    let link = FakeLink(mac, tabs: [.row("idle")])
    let state = AppState(macs: try makeMacs(link))
    await state.start(.new(in: workspace), at: place, agent: "claude")
    #expect(link.starts.map(\.source) == [source])
  }
}
