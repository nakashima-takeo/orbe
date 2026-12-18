import Foundation

/// PR のパネルの列状態観測・コメント数・操作（再読込・ブラウザ表示・スレッド表示・作成・PR 変化の観測）。
extension PrPanel {
  /// 列の状態。表示中タブの列に選択可能な行があれば `.rows`。無ければ、worktree の今の PR の答えを読んでいる・
  /// PR があってその中身を読んでいる間は `.coming`、それ以外は `.none`。
  var listState: EditorListState {
    let hasRows = tab == .commits ? commitTree.hasSelectableRows : !layout.items.isEmpty
    if hasRows { return .rows }
    if case .reading = pullRequest.answer { return .coming }
    return state?.isReading == true ? .coming : .none
  }

  /// 列の状態を観測し、`reported` から変わったら知らせる。
  func observeListState(_ reported: EditorListState) {
    withObservationTracking {
      _ = listState
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        let state = self.listState
        if state != reported { self.onListStateChange() }
        self.observeListState(state)
      }
    }
  }

  /// ファイル `path` の、今の diff に置けるスレッドのコメントの総数（PR ごとの状態の置き方から導いた値を読む）。
  func commentCount(of path: String) -> Int {
    state?.placements.commentCounts[path] ?? 0
  }

  /// 再読込——読みの失敗の閉じた印を外し、今のブランチの PR を引き直し、PR があればその中身と未完了コミットも読み直す。
  func refresh() {
    pullRequest.clearReadingFailureDismissal()
    pullRequest.reload()
    state?.reload()
    commitTree.reloadIncomplete()
  }

  /// PR の GitHub のページをブラウザで開く。
  func openOnGitHub() {
    guard let url = state?.content.flatMap({ URL(string: $0.url) }) else { return }
    onOpenURL(url)
  }

  /// 概要の未解決のスレッドの「表示」を押した。今の diff に置ける行ならその場所を開くよう面へ頼み、置けない行なら GitHub の
  /// PR を開く（レビューのポップアップの未送信のコメントの行と同じ決まり）。
  func showThread(_ thread: PullRequestState.UnresolvedThread) {
    guard thread.isPlaceable else { return openOnGitHub() }
    onRevealThread(thread)
  }

  /// PR の作成ページをブラウザで開く（ブランチが GitHub に無いと確かめられた間は押せない）。
  func createPullRequest() {
    guard case .noPullRequest(let creation) = pullRequest.answer, creation.published != .no,
      let url = creation.url
    else { return }
    onOpenURL(url)
  }

  /// ツリーかリストかを切り替える（アプリ全体の選択へ書く）。
  func toggleViewAsTree() {
    onViewAsTree(!asTree)
    rebuild()
  }
}

/// worktree の今の PR が替わった・その PR の状態が変わったら、行の組を組み直す（元が同じなら組み直さない）。
extension PrPanel: BranchPullRequestObserver {
  func branchPullRequestDidChange(_ pullRequest: BranchPullRequest) {
    rebuild()
    onPullRequestChange()
  }
}
