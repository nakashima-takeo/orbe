import Foundation

extension L10n {
  static let worktreePaletteTable: [L10nKey: (ja: String, en: String)] = [
    .worktreePaletteLaunchSuffix: ("を新しいタブで起動", "· new tab"),
    .worktreePaletteQueryPlaceholder: (
      "ブランチを検索、または新しいブランチ名を入力", "Search branches, or type a new branch name"
    ),
    .worktreePalettePreparing: ("作成中…", "Preparing…"),
    .worktreePaletteCheckingRemote: ("リモートのブランチを確かめています…", "Checking remote branches…"),
    .worktreePaletteHintSelect: ("選択", "Select"),
    .worktreePaletteHintClose: ("閉じる", "Close"),
    .worktreePaletteErrNotGitRepo: (
      "git リポジトリを解決できませんでした", "Couldn't resolve a git repository"
    ),
    .worktreePaletteErrFetchExcludesBranch: (
      "remote「%1$@」の fetch の設定が、ブランチ「%2$@」を対象にしていません。"
        + "「git remote set-branches --add %1$@ '*'」を実行すると、この remote のすべてのブランチを対象にできます。",
      "The fetch settings of remote “%1$@” do not include branch “%2$@”. "
        + "Run git remote set-branches --add %1$@ '*' to include all branches of this remote."
    ),
    .worktreePaletteThisDirectory: ("このディレクトリ", "This directory"),
    .worktreePaletteCurrentTag: ("現在", "current"),
    .worktreePaletteDefaultTag: ("既定", "default"),
    .worktreePaletteTargetLabel: ("起動先", "Launch"),
    .worktreePaletteBaseLabel: ("ベース", "Base"),
    .worktreePaletteBasePreviousTag: ("前回", "last"),
    .worktreePaletteBaseOther: ("ほか…", "Other…"),
    .worktreePaletteEnterOpen: ("%1$@ で %2$@ を新しいタブで開く", "Open %2$@ in %1$@ in a new tab"),
    .worktreePaletteEnterCheckout: ("%1$@ を %2$@ で開く", "Open %1$@ in %2$@"),
    .worktreePaletteEnterCreate: (
      "%1$@ を %3$@ から作り %2$@ で開く", "Create %1$@ from %3$@ and open %2$@"
    ),
    .worktreePaletteEnterPickBase: ("ベースを選ぶ", "Choose a base"),
    .worktreePaletteBaseQueryPlaceholder: ("ベースのブランチを検索", "Search for a base branch"),
    .worktreePaletteBaseNoMatch: ("一致するブランチはありません", "No matching branches"),
    .worktreePaletteBasePickEnter: ("%1$@ をベースにする", "Use %1$@ as the base"),
    .worktreeCleanBack: ("esc 戻る", "esc Back"),
    .worktreeCleanSectionSafe: (
      "安全 — worktree を削除（対象によってはローカルブランチも削除）",
      "Safe — deletes the worktree (and, for some, its local branch)"
    ),
    .worktreeCleanSectionCaution: ("確認 — 消えるものがあります", "Check — something will be lost"),
    .worktreeCleanSectionInUse: ("使用中 — 削除できません", "In use — can't be deleted"),
    .worktreeCleanExecute: ("%@を削除", "Delete %@"),
    .worktreeCleanExecuteWithBranches: ("%@と%@を削除", "Delete %@ (+%@)"),
    .worktreeCleanExecuteWorktreesOne: ("worktree %lld 件", "%lld worktree"),
    .worktreeCleanExecuteWorktreesOther: ("worktree %lld 件", "%lld worktrees"),
    .worktreeCleanExecuteBranchesOne: ("ローカルブランチ %lld 件", "%lld branch"),
    .worktreeCleanExecuteBranchesOther: ("ローカルブランチ %lld 件", "%lld branches"),
    .worktreeCleanBranchLabel: ("ブランチ %@:", "Branch %@:"),
    .worktreeCleanBranchKeep: ("残す", "Keep"),
    .worktreeCleanBranchDelete: ("削除", "Delete"),
    .worktreeCleanLossNote: ("%@ も消えます", "%@ will be lost too"),
    .worktreeCleanProgress: ("%lld / %lld 件", "%lld / %lld"),
    .worktreeCleanIrreversibleNote: ("実行済みは戻りません", "Deletions cannot be undone"),
    .worktreeCleanCollapsedNote: ("未選択の行は畳んで非表示", "Unselected rows are collapsed"),
    .worktreeCleanCancel: ("中断", "Stop"),
    .worktreeCleanCancelling: ("中断中…", "Stopping…"),
    .worktreeCleanRowRemoved: ("worktree を削除しました", "Removed the worktree"),
    .worktreeCleanRowRemovedWithBranch: (
      "worktree と %@ を削除しました", "Removed the worktree and %@"
    ),
    .worktreeCleanRowPruned: ("prune しました(実体なし)", "Pruned (no directory)"),
    .worktreeCleanRowPrunedWithBranch: (
      "prune と %@ を削除しました(実体なし)", "Pruned (no directory) and removed %@"
    ),
    .worktreeCleanRowRunning: ("worktree rm 実行中…", "Running worktree rm…"),
    .worktreeCleanRowPending: ("待機中 — worktree を削除", "Waiting — delete the worktree"),
    .worktreeCleanRowPendingWithBranch: (
      "待機中 — worktree + ブランチを削除", "Waiting — delete the worktree + branch"
    ),
    .worktreeCleanRowSkipped: ("中断のため未実行", "Not run (stopped)"),
    .worktreeCleanTally: ("%lld 成功 · %lld 失敗", "%lld succeeded · %lld failed"),
    .worktreeCleanRetryAll: ("失敗分を再試行", "Retry the failures"),
    .worktreeCleanRetry: ("再試行", "Retry"),
    .worktreeCleanOpenTab: ("タブで開く", "Open in a tab"),
    .worktreeCleanFailedDirty: (
      "未コミットの変更があるため中止しました", "Stopped: there are uncommitted changes"
    ),
    .worktreeCleanFailedOperation: (
      "git 操作が進行中のため中止しました", "Stopped: a git operation is in progress"
    ),
    .worktreeCleanFailedSubmoduleCommitsOne: (
      "サブモジュールの、リモートに無いコミットが %lld 件に増えたため中止しました",
      "Stopped: submodules now have %lld commit not on a remote"
    ),
    .worktreeCleanFailedSubmoduleCommitsOther: (
      "サブモジュールの、リモートに無いコミットが %lld 件に増えたため中止しました",
      "Stopped: submodules now have %lld commits not on a remote"
    ),
    .worktreeCleanFailedSubmoduleUnverified: (
      "サブモジュールの、リモートに無いコミットを確認できないため中止しました",
      "Stopped: couldn't check submodules for commits not on a remote"
    ),
    .worktreeCleanFailedOwnCommitsOne: (
      "独自コミットが %lld 件に増えたため中止しました", "Stopped: there is now %lld own commit"
    ),
    .worktreeCleanFailedOwnCommitsOther: (
      "独自コミットが %lld 件に増えたため中止しました", "Stopped: there are now %lld own commits"
    ),
    .worktreeCleanFailedOwnCommitsUnverified: (
      "独自コミットを確認できないため中止しました", "Stopped: couldn't check for own commits"
    ),
    .worktreeCleanFailedInnerWorktreesOne: (
      "中に worktree が %lld 件あるため中止しました", "Stopped: there is %lld nested worktree"
    ),
    .worktreeCleanFailedInnerWorktreesOther: (
      "中に worktree が %lld 件あるため中止しました", "Stopped: there are %lld nested worktrees"
    ),
    .worktreeCleanFailedInnerUnverified: (
      "中の worktree を確認できないため中止しました", "Stopped: couldn't check for nested worktrees"
    ),
    .worktreeCleanFailedInnerDirty: (
      "中の worktree に未コミットの変更などがあるため中止しました",
      "Stopped: a nested worktree has uncommitted changes or similar"
    ),
    .worktreeCleanFailedTabOpen: ("タブで使用中のため中止しました", "Stopped: in use by a tab"),
    .worktreeCleanFailedUnsavedDocument: (
      "エディターに未保存の変更があるため中止しました", "Stopped: there are unsaved changes in the editor"
    ),
    .worktreeCleanFailedUsedByJob: ("ジョブが使用中のため中止しました", "Stopped: in use by a job"),
    .worktreeCleanFailedWorktree: ("削除できませんでした", "Couldn't delete"),
    .worktreeCleanFailedBranch: (
      "worktree は削除 · ブランチは残しました", "Worktree removed · branch kept"
    ),
    .worktreeCleanPrunable: ("prunable · 実体なし", "prunable · no directory"),
    .worktreeCleanUncommittedOne: ("未コミット %lld ファイル", "%lld uncommitted file"),
    .worktreeCleanUncommittedOther: ("未コミット %lld ファイル", "%lld uncommitted files"),
    .worktreeCleanUntrackedOne: ("untracked %lld ファイル", "%lld untracked file"),
    .worktreeCleanUntrackedOther: ("untracked %lld ファイル", "%lld untracked files"),
    .worktreeCleanSubmoduleCommitsOne: (
      "サブモジュールの、リモートに無いコミット %lld 件", "%lld submodule commit not on a remote"
    ),
    .worktreeCleanSubmoduleCommitsOther: (
      "サブモジュールの、リモートに無いコミット %lld 件", "%lld submodule commits not on a remote"
    ),
    .worktreeCleanInnerWorktreesOne: ("中の worktree %lld 件", "%lld nested worktree"),
    .worktreeCleanInnerWorktreesOther: ("中の worktree %lld 件", "%lld nested worktrees"),
    .worktreeCleanInProgress: ("%@ 進行中", "%@ in progress"),
    .worktreeCleanOnRemote: ("リモート反映済み", "On remote"),
    .worktreeCleanUnpushed: ("未 push · ローカルのみ", "Unpushed · local only"),
    .worktreeCleanOwnCommitsOne: ("独自コミット %lld 件", "%lld own commit"),
    .worktreeCleanOwnCommitsOther: ("独自コミット %lld 件", "%lld own commits"),
    .worktreeCleanAgentWorking: ("agent 作業中", "agent working"),
    .worktreeCleanAgentWaiting: ("agent 入力待ち", "agent waiting for input"),
    .worktreeCleanTabOpen: ("タブで表示中", "Open in a tab"),
    .worktreeCleanUnsavedDocument: ("未保存の変更", "Unsaved changes"),
    .worktreeCleanUsedByJob: ("ジョブが使用中", "Used by a job"),
    .worktreeCleanUnverified: ("情報取得に失敗", "Couldn't fetch info"),
    .worktreePaletteRefreshSection: ("開き方", "How to open"),
    .worktreePaletteRefreshTitle: ("最新化して作成", "Update, then create"),
    .worktreePaletteRefreshAsIsTitle: ("そのまま作成", "Create as is"),
    .worktreePaletteRefreshDesc: (
      "fetch → fast-forward → %@ と同じ地点から", "fetch → fast-forward → start from %@"
    ),
    .worktreePaletteRefreshAsIsDesc: ("ローカルの %@ のまま · %@", "local %@ as is · %@"),
    .worktreePaletteRefreshBehindOne: (
      "— %1$@ より %2$lld コミット遅れています", "— %2$lld commit behind %1$@"
    ),
    .worktreePaletteRefreshBehindOther: (
      "— %1$@ より %2$lld コミット遅れています", "— %2$lld commits behind %1$@"
    ),
    .worktreePaletteRefreshFailedHeader: ("— 最新化に失敗（%@）", "— update failed (%@)"),
    .worktreePaletteRefreshFailedDesc: ("%@ に失敗 — %@", "%@ failed — %@"),
    .worktreePaletteRefreshDiverged: ("%@ と分岐", "diverged from %@"),
    .worktreePaletteRefreshRetry: ("r 再試行", "r Retry"),
    .worktreePaletteHintRetry: ("再試行", "Retry"),
    .worktreePaletteHintBack: ("戻る", "Back"),
    .worktreePalettePrepRefreshed: ("を最新化して", "· updated ·"),
    .worktreePalettePrepAsIs: ("をそのまま", "· as is ·"),
    .worktreePaletteRefreshing: (
      "最新化中… %@ を fetch → fast-forward", "Updating… fetch → fast-forward %@"
    ),
    .worktreePaletteFirstInputIssue: (
      "Issue #%1$@ に取り掛かってください。内容は gh で読んでください: %2$@",
      "Work on issue #%1$@. Read it with gh: %2$@"
    ),
    .worktreePaletteFirstInputPullRequest: (
      "PR #%1$@ のブランチです。内容は gh で読んでください: %2$@",
      "This is the branch of PR #%1$@. Read it with gh: %2$@"
    ),
    .worktreePaletteCategoryAll: ("すべて", "All"),
    .worktreePaletteCategoryClean: ("掃除", "Clean up"),
    .worktreePaletteRailHint: ("← / → ペイン移動", "← / → Switch pane"),
    .worktreePaletteRailExec: (
      "%1$@ カテゴリ切替 · %2$@ 一覧へ", "%1$@ Switch category · %2$@ Go to the list"
    ),
    .worktreePaletteFilterExec: (
      "%1$@ 選択 · %2$@ 切替 · %3$@ 一覧へ", "%1$@ Select · %2$@ Toggle · %3$@ Go to the list"
    ),
    .worktreePaletteMainTag: ("本体", "root"),
    .worktreePaletteMainDefault: ("デフォルト", "default"),
    .worktreePaletteQuickCreate: ("新しいブランチで始める", "Start on a new branch"),
    .worktreePaletteQuickCreateDetail: ("ブランチ名を自動生成", "Branch name generated"),
    .worktreePaletteCreateDetail: ("を新しいブランチで始める", "— start on a new branch"),
    .worktreePaletteNewBranchTag: ("新規ブランチ", "new branch"),
    .worktreePaletteFromBase: ("%@ から", "from %@"),
    .worktreePaletteWorkInProgress: ("作業途中", "in progress"),
    .worktreePaletteInTab: ("タブ中", "in a tab"),
    .worktreePaletteNoCandidates: ("候補なし", "No candidates"),
    .worktreePaletteEnterMain: (
      "%1$@（本体）で %2$@ を新しいタブで開く", "Open %2$@ in %1$@ (root) in a new tab"
    ),
    .worktreePaletteEnterQuickCreate: (
      "%2$@ から新しいブランチを作り %1$@ で開く", "Create a new branch from %2$@ and open %1$@"
    ),
    .worktreePaletteEnterResume: ("%1$@ を %2$@ で再開", "Resume %1$@ in %2$@"),
    .worktreePalettePreviewNoMatch: ("一致する項目がありません", "No matching items"),
    .worktreePalettePreviewNoMatchBody: (
      "別の語で検索するか、新しいブランチ名を入力してください。", "Search with other words, or type a new branch name."
    ),
    .worktreePalettePreviewMain: ("本体リポジトリ", "Repository root"),
    .worktreePalettePreviewMainBody: (
      "ブランチを切らずに、本体のディレクトリで新しいタブを開きます。",
      "Opens a new tab in the repository root without creating a branch."
    ),
    .worktreePalettePreviewQuickTitle: (
      "ブランチ名を考えずに新しいブランチで始める", "Start on a new branch without naming it"
    ),
    .worktreePalettePreviewProvisional: ("仮の名前 %@", "Name: %@"),
    .worktreePalettePreviewQuickBody: (
      "今のブランチに影響させず、独立したブランチですぐに始められます。",
      "Start right away on a separate branch without touching the current one."
    ),
    .worktreePalettePreviewCreateTitle: ("%@ を新しいブランチで始める", "Start %@ as a new branch"),
    .worktreePalettePreviewNoUpstream: ("upstream なし", "No upstream"),
    .worktreePalettePreviewResume: ("作業途中のブランチ", "Work in progress"),
    .worktreePalettePreviewLocal: ("ローカルブランチ", "Local branch"),
    .worktreePalettePreviewRemote: ("リモートブランチ", "Remote branch"),
    .worktreePalettePreviewInTab: ("タブで開いています", "Open in a tab"),
    .worktreePalettePreviewResumeBody: ("%@ を、そのまま新しいタブで再開します。", "Resumes %@ as is in a new tab."),
    .worktreePalettePreviewDirtyBodyOne: (
      "未コミットの変更が %1$lld 件残る %2$@ を、そのまま新しいタブで再開します。",
      "Resumes %2$@ as is, with %1$lld uncommitted change, in a new tab."
    ),
    .worktreePalettePreviewDirtyBodyOther: (
      "未コミットの変更が %1$lld 件残る %2$@ を、そのまま新しいタブで再開します。",
      "Resumes %2$@ as is, with %1$lld uncommitted changes, in a new tab."
    ),
    .worktreePalettePreviewLocalBody: ("このブランチを新しいタブで開きます。", "Opens this branch in a new tab."),
    .worktreePalettePreviewBehindBodyOne: (
      "%1$@ より %2$lld コミット遅れています。↵ で、最新化してから開くかを選べます。",
      "%2$lld commit behind %1$@. Press ↵ to choose whether to update it before opening."
    ),
    .worktreePalettePreviewBehindBodyOther: (
      "%1$@ より %2$lld コミット遅れています。↵ で、最新化してから開くかを選べます。",
      "%2$lld commits behind %1$@. Press ↵ to choose whether to update it before opening."
    ),
    .worktreePalettePreviewRemoteBody: (
      "%1$@ を追跡するローカルブランチ %2$@ を作り、新しいタブで開きます。",
      "Creates local branch %2$@ tracking %1$@ and opens it in a new tab."
    ),
    .worktreePalettePreviewInTabBody: (
      "タブで開いている %@ に、新しいタブを足します。", "Adds a new tab to %@, which is already open in a tab."
    ),
    .worktreeCleanSelectHint: ("space 選択", "space Select"),
    .worktreeCleanAlsoDeleteBranch: ("ブランチも削除", "branch too"),
    .worktreePaletteRepoQueryPlaceholder: (
      "ブランチ・#Issue / PR を検索、または新しいブランチ名を入力",
      "Search branches, #issues and PRs, or type a new branch name"
    ),
    .worktreePaletteFilterAssigned: ("担当が自分", "Assigned to me"),
    .worktreePaletteFilterAuthored: ("作成者が自分", "Created by me"),
    .worktreePaletteFilterReviewRequested: ("レビュー依頼", "Review requests"),
    .worktreePaletteGitHubLoading: ("読み込み中…", "Loading…"),
    .worktreePaletteGitHubStale: ("更新に失敗", "Couldn’t update"),
    .worktreePaletteGitHubGhMissing: (
      "gh が見つかりません — Issue・PR を出すには gh を入れてください",
      "gh isn’t installed — install gh to list issues and PRs"
    ),
    .worktreePaletteGitHubGhUnauthed: (
      "gh が認証されていません — gh auth login で認証してください", "gh isn’t signed in — run gh auth login"
    ),
    .worktreePaletteGitHubNotFound: (
      "このリポジトリの GitHub のリポジトリが見つかりません", "No GitHub repository found for this repository"
    ),
    .worktreePaletteGitHubFailedIssues: ("Issue を取得できませんでした", "Couldn’t fetch issues"),
    .worktreePaletteGitHubFailedPullRequests: ("PR を取得できませんでした", "Couldn’t fetch PRs"),
    .worktreePaletteGitHubEmptyIssues: ("open な Issue はありません", "No open issues"),
    .worktreePaletteGitHubEmptyPullRequests: ("open な PR はありません", "No open PRs"),
    .worktreePaletteNoFilteredIssues: (
      "絞り込みに一致する Issue はありません", "No issues match the filters"
    ),
    .worktreePaletteNoFilteredPullRequests: (
      "絞り込みに一致する PR はありません", "No PRs match the filters"
    ),
    .worktreePaletteCrossCategoryHint: ("「すべて」に %lld 件一致しています", "%lld matches in All"),
    .worktreePaletteCrossCategoryShowAll: ("すべてを表示", "Show all"),
    .worktreePaletteChecksFailure: ("CI 失敗", "CI failed"),
    .worktreePaletteChecksSuccess: ("CI 通過", "CI passed"),
    .worktreePaletteChecksPending: ("CI 実行中", "CI running"),
    .worktreePalettePRDraft: ("下書き", "Draft"),
    .worktreePalettePRReviewRequired: ("レビュー待ち", "Review required"),
    .worktreePalettePRApproved: ("承認済み", "Approved"),
    .worktreePalettePRChangesRequested: ("修正依頼", "Changes requested"),
    .worktreePaletteUnopenableTag: ("開けない", "can’t open"),
    .worktreePaletteOpenInBrowser: ("ブラウザで開く", "Open in browser"),
    .worktreePalettePreviewAssignees: ("担当: %@", "Assigned: %@"),
    .worktreePaletteSelf: ("自分", "me"),
    .worktreePalettePreviewOpenBranch: ("%@ を開く", "Opens %@"),
    .worktreePalettePreviewOpenHead: ("head ブランチ %@ を開く", "Opens head branch %@"),
    .worktreePalettePassIssue: ("#%@ をプロンプトに渡す", "Pass #%@ to the prompt"),
    .worktreePalettePassPullRequest: ("PR #%@ をプロンプトに渡す", "Pass PR #%@ to the prompt"),
    .worktreePaletteEnterPullRequest: ("PR %1$@（%2$@）を %3$@ で開く", "Open PR %1$@ (%2$@) in %3$@"),
    .worktreePaletteCannotOpen: ("開けません — %@", "Can’t open — %@"),
    .worktreePaletteCheckingBranch: ("ブランチを確かめています…", "Checking the branch…"),
    .worktreePaletteReasonNoRemote: (
      "ローカルに %@ を指す remote がありません。git remote add で追加すると開けます。",
      "No local remote points to %@. Add one with git remote add to open it."
    ),
    .worktreePaletteReasonNoRemoteShort: ("%@ を指す remote がありません", "no remote for %@"),
    .worktreePaletteReasonHeadRepoGone: (
      "PR の head のリポジトリが削除されています。", "The PR’s head repository has been deleted."
    ),
    .worktreePaletteReasonHeadRepoGoneShort: (
      "head のリポジトリが削除されています", "head repository deleted"
    ),
    .worktreePaletteReasonUnverified: (
      "ローカルのブランチ %@ が、この PR の head と同じブランチか確かめられません。push 先の remote を確かめてください。",
      "Can’t confirm that local branch %@ is this PR’s head. Check its push remote."
    ),
    .worktreePaletteReasonUnverifiedShort: (
      "同名のブランチ %@ を確かめられません", "can’t confirm branch %@"
    ),
    .worktreePaletteReasonNotFound: (
      "ブランチ %@ がローカルに無く、fetch できる remote もありません。",
      "Branch %@ isn’t available locally, and no remote can fetch it."
    ),
    .worktreePaletteReasonNotFoundShort: ("ブランチ %@ を fetch できません", "can’t fetch branch %@"),
    .worktreePaletteReasonCannotCreate: (
      "ブランチ %@ を作れません。既存のブランチと名前がぶつかるか、作成先に worktree がすでにあります。",
      "Can’t create branch %@. Its name conflicts with an existing branch, "
        + "or a worktree already exists at its location."
    ),
    .worktreePaletteReasonCannotCreateShort: ("ブランチ %@ を作れません", "can’t create branch %@"),
  ]
}
