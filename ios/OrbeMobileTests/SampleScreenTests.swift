import Testing

@testable import OrbeMobile

@MainActor struct SampleScreenTests {
  @Test(
    "計画と、Mac でだけ答えられる待ちの画面から始めると、一覧の待ちは、その 1 件だけ増える",
    arguments: [
      (.plan, ["deploy スクリプトの整理", "自動再接続", "emit API の移行", "依存パッケージの更新"]),
      (.mac, ["deploy スクリプトの整理", "セル描画の修正", "emit API の移行", "依存パッケージの更新"]),
    ] as [(SampleScreen, [String])])
  func screenAddsOnlyItsOwnWait(screen: SampleScreen, titles: [String]) {
    #expect(screen.makeState().agents.waiting.map(\.title) == titles)
  }

  @Test(
    "中身を読み取れない見本を除き、すべての見本の画面で、始めに開く項目と、ホームの一覧の項目に中身がある",
    arguments: SampleScreen.allCases)
  func everyScreenHasContent(screen: SampleScreen) throws {
    let state = screen.makeState()
    let agents = state.agents
    var subjects = (agents.waiting + agents.done + agents.working).map(\.subject)
    for case .detail(let subject) in state.path { subjects.append(subject) }
    for subject in subjects {
      let detail = try state.detail(subject)
      let hasContent =
        switch detail.body {
        case .content(.message, _), .content(.loading, _): false
        case .request, .content, .start: true
        }
      #expect(hasContent == (screen != .unreadable), "\(detail.header.title)")
    }
    let isRoot = [.list, .offline, .spaces, .connecting, .none, .starts, .ended].contains(screen)
    #expect(state.path.isEmpty == isRoot)
  }
}
