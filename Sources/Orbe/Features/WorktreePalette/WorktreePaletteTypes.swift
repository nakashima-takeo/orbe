import Foundation

/// 決定（↵／行タップ）の対象。外（`onExecute`）へ届くのは行き先と最初の入力の元だけで、ベースを選ぶ画面へ入る
/// 決定と、行き先がまだ決まらない決定の預かりはパレットの中で処理する。
enum WorktreePaletteAction: Equatable {
  case open(WorktreeDestination)
  /// 新しいブランチ。ベースは行ではなく下部プレビューのベースの選択が決める（決定の時点で読む）。
  case createBranch(name: String)
  /// Issue・PR から始める。行き先は決定の時点の決め方の材料で決める。
  case startItem(kind: GitHubItemKind, number: Int)
}

/// 右ペインに重なる画面とその状態。同時に重なるのは 1 つだけ。
enum WorktreePaletteSubscreen {
  case refresh(WorktreePaletteRefreshModel)
  case basePicker(WorktreeBasePickerModel)
}

/// worktree パレットの右ペインの中身。カテゴリと、重なっている画面（`WorktreePaletteSubscreen`）から導く。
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
  case list, rail, filter(GitHubItemFilter)
}

/// ⇥ 巡回で選ぶ起動先。解決したディレクトリで agent を実行するか、素の shell を開くか。
enum WorktreePaletteTarget: Equatable {
  case agent(AgentLaunchOption)
  case shell

  /// 識別子名。agent は command、shell はリテラル。
  var name: String {
    switch self {
    case .agent(let option): option.command
    case .shell: "shell"
    }
  }

  /// ボタン・フッターに出すローカライズ済み表示名。
  func displayName(l10n: LocalizationStore) -> String {
    switch self {
    case .agent(let option): option.displayName(l10n: l10n)
    case .shell: "shell"
    }
  }
}
