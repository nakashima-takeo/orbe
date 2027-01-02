import Foundation

extension PrPanel {
  var listState: EditorListState {
    let hasRows = tab == .commits ? commitTree.hasSelectableRows : !layout.items.isEmpty
    if hasRows { return .rows }
    if case .reading = pullRequest.answer { return .coming }
    return state?.isReading == true ? .coming : .none
  }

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

  func commentCount(of path: String) -> Int {
    state?.placements.commentCounts[path] ?? 0
  }

  func refresh() {
    pullRequest.clearReadingFailureDismissal()
    pullRequest.reopenRepositoryIfFailed()
    pullRequest.reload()
    state?.reload()
    commitTree.reloadIncomplete()
  }

  func openOnGitHub() {
    guard let url = state?.content.flatMap({ URL(string: $0.url) }) else { return }
    onOpenURL(url)
  }

  func showThread(_ thread: PullRequestState.UnresolvedThread) {
    guard thread.isPlaceable else { return openOnGitHub() }
    onRevealThread(thread)
  }

  func createPullRequest() {
    guard case .noPullRequest(let creation) = pullRequest.answer, creation.published != .no,
      let url = creation.url
    else { return }
    onOpenURL(url)
  }

  func toggleViewAsTree() {
    onViewAsTree(!asTree)
    rebuild()
  }
}

extension PrPanel: BranchPullRequestObserver {
  func branchPullRequestDidChange(_ pullRequest: BranchPullRequest) {
    rebuild()
    onPullRequestChange()
  }
}
