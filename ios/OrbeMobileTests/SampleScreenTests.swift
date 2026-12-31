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

  @Test("すべての画面が、見本のデータで開く", arguments: SampleScreen.allCases) func everyScreenHasContent(
    screen: SampleScreen
  ) {
    let state = screen.makeState()
    for case .detail(let subject) in state.path {
      #expect(Detail(subject, in: state) != nil)
    }
    let isRoot = [.list, .offline, .spaces, .connecting, .none].contains(screen)
    #expect(state.path.isEmpty == isRoot)
  }
}
