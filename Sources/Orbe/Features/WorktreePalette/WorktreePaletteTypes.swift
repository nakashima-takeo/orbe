import Foundation

/// 決定（↵／行タップ）の対象。外（`onExecute`）へ届くのは行き先だけで、ディレクトリを解決しない行為
/// （clean 画面・ベースを選ぶ画面）はパレットの中で畳む。
enum WorktreePaletteAction: Equatable {
  case open(WorktreeDestination)
  /// 打った名前の新しいブランチ。ベースは行ではなくベースのバーの選択が決める（決定の時点で読む）。
  case createBranch(name: String)
  /// worktree の欄の末尾の `clean` 行。決定でパレット内の clean 画面へ入る。
  case clean
}

/// worktree パレットの中身。器（カード枠・焦点契約・高さ契約）は共通で、中身だけ切り替わる。
enum WorktreePaletteMode: Equatable {
  case list, clean
  /// 遅れた Local branch を最新化してから作るかを選ぶ画面。
  case refresh
  /// 新しいブランチのベースを、ブランチの一覧から選ぶ画面。
  case basePicker
}

/// ⇥ 巡回で選ぶ起動先。解決した worktree で agent を走らせるか、素の shell を開くか。
enum WorktreePaletteTarget: Equatable {
  case agent(ResolvedAgent)
  case shell

  /// ボタン・フッターに出す名前。agent は raw command、shell はリテラル（技術語で日英同一）。
  var name: String {
    switch self {
    case .agent(let agent): agent.command
    case .shell: "shell"
    }
  }
}
