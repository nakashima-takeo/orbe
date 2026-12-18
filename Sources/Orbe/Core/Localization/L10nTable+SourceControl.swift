import Foundation

/// エディター面のソース管理の文言分冊。本体 `L10n.table` が結合する。
extension L10n {
  static let sourceControlTable: [L10nKey: (ja: String, en: String)] = [
    .editorScmAllChanges: ("すべての変更", "All Changes"),
    .editorScmStaged: ("ステージ済み", "Staged"),
    .editorScmChanges: ("変更", "Changes"),
    .editorScmGraph: ("グラフ", "Graph"),
    .editorScmNone: ("なし", "None"),
    .editorScmListStaged: ("ステージ済みの変更のみ表示", "Staged Changes Only"),
    .editorScmListChanges: ("未ステージの変更のみ表示", "Unstaged Changes Only"),
    .editorScmListTitleStaged: ("ステージ済み（一覧）", "Staged (List)"),
    .editorScmListTitleChanges: ("未ステージの変更（一覧）", "Unstaged Changes (List)"),
    .editorScmListFilesOne: ("%lld ファイル", "%lld file"),
    .editorScmListFilesOther: ("%lld ファイル", "%lld files"),
    .editorScmListEmptyStaged: ("ステージ済みの変更はありません", "No staged changes"),
    .editorScmListEmptyChanges: ("未ステージの変更はありません", "No unstaged changes"),
    .editorScmBandShowAll: ("すべて表示", "Show All"),
    .editorScmBandUnstage: ("解除", "Unstage"),
    .editorScmBandDiscard: ("破棄", "Discard"),
    .editorScmBandStage: ("ステージ", "Stage"),
    .editorDiffBack: ("一覧", "List"),
    .editorScmPlaceholder: ("メッセージ", "Message"),
    .editorScmCommit: ("コミット", "Commit"),
    .editorScmStagedDetail: ("ステージ済み", "Staged"),
    .editorScmCommitWithStaged: ("コミット、ステージ済み %@", "Commit, staged %@"),
    .editorScmSync: ("同期", "Sync Changes"),
    .editorScmSyncUpstreamGone: (
      "同期（upstream の %@ がリモートにありません）", "Sync Changes (the upstream %@ isn't on the remote)"
    ),
    .editorScmPublish: ("ブランチを公開", "Publish Branch"),
    .editorScmMoreActions: ("その他の操作", "More Actions"),
    .editorScmCommitActions: ("その他のコミット操作", "More Commit Actions"),
    .editorScmAmend: ("コミット (amend)", "Commit (Amend)"),
    .editorScmCommitAndPush: ("コミットしてプッシュ", "Commit & Push"),
    .editorScmUndo: ("最後のコミットを取り消す", "Undo Last Commit"),
    .editorScmPull: ("プル", "Pull"),
    .editorScmPush: ("プッシュ", "Push"),
    .editorScmFetch: ("フェッチ", "Fetch"),
    .editorScmRefresh: ("再読込", "Refresh"),
    .editorScmStage: ("変更をステージ", "Stage Changes"),
    .editorScmUnstage: ("ステージを解除", "Unstage Changes"),
    .editorScmDiscard: ("変更を破棄", "Discard Changes"),
    .editorScmStageAll: ("すべての変更をステージ", "Stage All Changes"),
    .editorScmUnstageAll: ("すべてのステージを解除", "Unstage All Changes"),
    .editorScmDiscardAll: ("すべての変更を破棄", "Discard All Changes"),
    .editorScmShowMore: ("さらに表示", "Show More"),
    .editorScmNoCommits: ("コミットはありません", "No Commits"),
    .editorScmUnpushedCommits: ("未 push のコミット %@", "Unpushed Commits %@"),
    .editorCommitLabel: ("コミット", "Commit"),
    .editorCommitUnpushed: ("未 push", "Unpushed"),
    .editorCommitChangedFilesOne: ("変更ファイル %lld", "%lld changed file"),
    .editorCommitChangedFilesOther: ("変更ファイル %lld", "%lld changed files"),
    .editorCommitMergeTag: ("merge", "merge"),
    .editorCommitMergeNote: (
      "マージコミット — 1 つ目の親 %@ との差分を表示しています",
      "Merge commit — showing diff against first parent %@"
    ),
    .editorCommitEmptyTitle: ("変更ファイルはありません", "No Changed Files"),
    .editorCommitEmptyBody: (
      "このコミットにはファイルの変更が含まれていません。", "This commit contains no file changes."
    ),
    .editorCommitEmptyChildNote: ("変更なし", "No changes"),
    .editorCommitUnavailableTitle: ("コミットを表示できません", "Can't Show Commit"),
    .editorCommitUnavailableChildNote: ("取得できません", "Unavailable"),
    .editorCommitFailureMissing: (
      "このコミットは手元のリポジトリに見つかりません。", "This commit isn't available in the local repository."
    ),
    .editorCommitFailureShallowParent: (
      "浅いクローンのため親コミットが手元にありません。",
      "The parent commit isn't available because this is a shallow clone."
    ),
    .editorCommitFailureParentMissing: (
      "親コミットが手元のリポジトリに見つかりません。",
      "The parent commit isn't available in the local repository."
    ),
    .editorCommitFailureRead: (
      "git からコミット情報を取得できませんでした。", "Couldn't read commit details from git."
    ),
    .editorCommitListTitle: ("%@（一覧）", "%@ (List)"),
    .editorCommitAllFiles: ("コミット %@（すべて一覧）", "Commit %@ (All Files)"),
    .editorCommitChangedFilesHeading: ("変更ファイル", "Changed Files"),
    .editorScmStop: ("止める", "Stop"),
    .editorScmRunningStage: ("ステージ中", "Staging"),
    .editorScmRunningUnstage: ("ステージを解除中", "Unstaging"),
    .editorScmRunningDiscard: ("変更を破棄中", "Discarding"),
    .editorScmRunningCommit: ("コミット中", "Committing"),
    .editorScmRunningAmend: ("コミット中 (amend)", "Committing (Amend)"),
    .editorScmRunningUndo: ("コミットを取り消し中", "Undoing Commit"),
    .editorScmRunningPull: ("プル中", "Pulling"),
    .editorScmRunningPush: ("プッシュ中", "Pushing"),
    .editorScmRunningFetch: ("フェッチ中", "Fetching"),
    .editorScmRunningSync: ("同期中", "Syncing"),
    .editorScmRunningPublish: ("ブランチを公開中", "Publishing Branch"),
    .editorScmRunningCommitAndPush: ("コミットしてプッシュ中", "Committing & Pushing"),
    .editorScmNotManaged: ("このフォルダは git で管理されていません", "This folder isn't a git repository"),
    .editorScmDiscardTitleOne: ("\"%@\" の変更を破棄しますか？", "Discard changes in \"%@\"?"),
    .editorScmDiscardTitleOther: ("%lld 件のファイルの変更を破棄しますか？", "Discard changes in %lld files?"),
    .editorScmDiscardMessage: (
      "作業ツリーを index の版に戻します。この操作は元に戻せません。",
      "The working tree goes back to the staged version. This can't be undone."
    ),
    .editorScmDiscardMessageWithTrash: ("%@%@", "%@ %@"),
    .editorScmDiscardToTrashOne: ("%lld 件はゴミ箱へ移します。", "%lld file goes to the Trash."),
    .editorScmDiscardToTrashOther: ("%lld 件はゴミ箱へ移します。", "%lld files go to the Trash."),
    .editorScmDiscardConfirm: ("破棄", "Discard"),
    .editorScmDiscardPartialTitleOne: ("%1$@ の %2$lld 行を破棄", "Discard %2$lld line in %1$@"),
    .editorScmDiscardPartialTitleOther: ("%1$@ の %2$lld 行を破棄", "Discard %2$lld lines in %1$@"),
    .editorScmDiscardPartialMessage: (
      "選択した箇所の変更は元に戻せません。", "Changes in the selected range can't be undone."
    ),
    .editorScmDiscardPartialTrashMessage: (
      "すべての行を破棄すると、このファイルはゴミ箱へ移ります。", "Discarding all lines moves this file to the Trash."
    ),
    .editorScmFailureCard: ("%@　%@", "%@: %@"),
    .editorScmFailureAuthentication: (
      "認証できませんでした。端末で git の認証（ssh の鍵・資格情報）を設定してください。",
      "Authentication failed. Set up git authentication (ssh key or credentials) in the terminal."
    ),
    .editorScmFailureHostKey: (
      "ホストの鍵を確かめられません。端末で一度 ssh で接続して鍵を登録してください。",
      "The host key couldn't be verified. Connect once with ssh in the terminal to add it."
    ),
    .editorScmFailurePushRejected: (
      "push できませんでした。リモートに取り込んでいない変更があります。先にプルしてください。",
      "Push was rejected. The remote has changes you don't have yet. Pull first."
    ),
    .editorScmFailureConflicted: (
      "プルが競合で止まりました（%@）。競合を解決してコミットしてください。rebase なら端末で続けてください。",
      "Pull stopped on conflicts (%@). Resolve them and commit, or continue the rebase in the terminal."
    ),
    .editorScmFailureInProgress: (
      "%@ の途中です。端末で終えてからプルしてください。", "A %@ is in progress. Finish it in the terminal, then pull."
    ),
    .editorScmFailureDetached: (
      "ブランチに居ないため（detached HEAD）、プル・プッシュできません。",
      "Not on a branch (detached HEAD), so you can't pull or push."
    ),
    .editorScmFailureUndoDetached: (
      "ブランチに居ないため（detached HEAD）、初回コミットは取り消せません。",
      "Not on a branch (detached HEAD), so the first commit can't be undone."
    ),
    .editorScmFailureNoUpstream: (
      "このブランチには upstream がありません。先にブランチを公開してください。",
      "This branch has no upstream. Publish the branch first."
    ),
    .editorScmFailureUpstreamGone: (
      "upstream の %@ がリモートにありません。端末で別のブランチに切り替えるか、upstream を設定し直してください。",
      "The upstream %@ isn't on the remote. Switch to another branch or set a new upstream in the terminal."
    ),
    .editorScmFailureNoPushDestination: (
      "push 先の remote がありません。端末で remote を追加してください。",
      "There's no remote to push to. Add one in the terminal."
    ),
    .editorScmFailureHeadPushed: (
      "最後のコミットは push 済みのため、書き換えませんでした。直すなら新しいコミットにしてください。",
      "The last commit has already been pushed, so it wasn't rewritten. Make a new commit to fix it."
    ),
    .editorScmFailureShallow: (
      "shallow clone の境界のコミットは取り消せません。", "The commit at the shallow clone boundary can't be undone."
    ),
    .editorScmFailureConflictsRemain: (
      "競合が残っています。競合を解決し、そのファイルをステージしてからコミットしてください。",
      "There are unresolved conflicts. Resolve them and stage those files before committing."
    ),
    .editorScmFailureContentMismatch: (
      "画面の表示とまだ食い違う変更があったため、何も書き込みませんでした。表示が追いつくのを待ってから、もう一度押してください。",
      "Something changed that the list doesn't show yet, so nothing was written. Wait for it to update, then retry."
    ),
    .editorScmFailureUnsupportedForPartial: (
      "このファイルは行や変更箇所ごとの操作に対応していません。ファイル単位で操作してください。",
      "This file doesn't support partial staging or discarding. Use file-level actions instead."
    ),
    .editorScmFailureUnsavedForPartial: (
      "未保存の変更があります。先に保存（⌘S）してください。",
      "This file has unsaved changes. Save first (⌘S) and try again."
    ),
    .editorScmFailureDiskChangedForPartial: (
      "ディスク上のファイルが外部で変更されています。衝突を解消してからもう一度試してください。",
      "This file was changed on disk outside Orbe. Resolve the conflict before retrying."
    ),
    .editorScmFailureNetworkBusy: (
      "この worktree で別のプル・プッシュ・フェッチが走っていたため、始めませんでした。終わってからもう一度試してください。",
      "Another pull, push, or fetch was running in this worktree, so this one didn't start. Try again when it finishes."
    ),
    .editorScmFailureRewriteDuringNetwork: (
      "この worktree でプル・プッシュ・フェッチが走っていたため、コミットを書き換えませんでした。終わってからもう一度試してください。",
      "A pull, push, or fetch was running in this worktree, so the commit wasn't rewritten. Try again when it finishes."
    ),
    .editorScmFailurePushDuringRewrite: (
      "この worktree で amend か最後のコミットの取り消しが走っていたため、プッシュしませんでした。終わってからもう一度試してください。",
      "An amend or undo was running in this worktree, so nothing was pushed. Try again when it finishes."
    ),
  ]
}
