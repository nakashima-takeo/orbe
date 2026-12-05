import Foundation

/// Enter で開く行き先。ディレクトリを解決して（既存の再利用／新規作成）起動する。解決に要る
/// 情報（既存 worktree パス等）を純粋ビルダが焼き込み、実行側（`prepareDirectory`）は分岐するだけにする。
enum WorktreeDestination: Equatable {
  /// 既存のディレクトリをそのまま開く（worktree の行・非 git の「このディレクトリ」の行）。
  case directory(path: String)
  case localBranch(name: String)
  /// name は `origin/x`（`refs/remotes/` を除いた正確な名前）。
  case remoteBranch(name: String, existingWorktree: String?)
  /// base から name の新しいブランチ（upstream なし）を切り、その worktree を作る。
  case newBranch(name: String, base: WorktreeBase)

  /// 作らずにそのまま開く既存のディレクトリ（リモートブランチの行は、そのブランチの worktree があるとき）。
  var existingDirectory: String? {
    switch self {
    case .directory(let path): path
    case .remoteBranch(_, let existing): existing
    case .localBranch, .newBranch: nil
    }
  }
}

/// 新しいブランチを切るベース。既定ブランチは**参照ではなく意図**として持ち、名前の解決を作成の直前まで
/// 遅らせる——提示時に読んだ名前を捕まえると、着地を待つあいだに fetch が `origin/HEAD` を作っても
/// （git の `followRemoteHEAD` 既定）フォールバックの固定名のまま撃ってしまう。
enum WorktreeBase: Equatable {
  case ref(String)
  case defaultBranch
}
