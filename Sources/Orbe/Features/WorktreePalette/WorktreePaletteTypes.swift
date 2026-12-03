import Foundation

/// 決定（↵／行タップ）の対象。外（`onExecute`）へ届くのは行き先だけで、ベースを選ぶ画面へ入る決定は
/// パレットの中で処理する。
enum WorktreePaletteAction: Equatable {
  case open(WorktreeDestination)
  /// 新しいブランチ。ベースは行ではなく下部プレビューのベースの選択が決める（決定の時点で読む）。
  case createBranch(name: String)
}

/// worktree パレットの右ペインの中身。カテゴリと、最新化・ベースを選ぶ画面のモデルの有無から導く。
enum WorktreePaletteMode: Equatable {
  case list, clean
  /// 遅れたローカルブランチを最新化してから開くかを選ぶ画面。
  case refresh
  /// 新しいブランチのベースを、ブランチの一覧から選ぶ画面。
  case basePicker
}

/// 左レールの項目。
enum WorktreePaletteCategory: CaseIterable, Equatable {
  case all, branches, issues, pullRequests, clean
}

/// 操作しているペイン。AppKit のフォーカス（入力欄かカードか）とは別の値。
enum WorktreePalettePane: Equatable {
  case list, rail
}

/// ⇥ 巡回で選ぶ起動先。解決したディレクトリで agent を実行するか、素の shell を開くか。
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
