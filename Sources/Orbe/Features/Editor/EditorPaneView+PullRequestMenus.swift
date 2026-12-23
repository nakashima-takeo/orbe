import AppKit

/// PR の変更ファイルの行・コメント・上のバーの札の右クリックのメニュー。項目は、右クリックした時点の PR・コメント・選んでいる
/// 文を対象に持つ（メニューを開いている間に worktree の PR やコメントが替わっても、別のものに効かない）。
extension EditorPaneView {
  /// 変更ファイルの行 `path` のメニュー。
  func pullRequestFileMenu(_ path: String) -> NSMenu? {
    guard let state = pullRequest.state, let content = state.content else { return nil }
    let url = EditorDiff.Key(root: pullRequest.root, path: path, kind: .pullRequest(state)).url
    let marks = !state.isViewed(path)
    let viewed = item(marks ? .editorPrMarkViewed : .editorPrUnmarkViewed) { _ in
      state.setViewed(marks, paths: [path])
    }
    return ActionMenu.make([
      [viewed] + openFileItems(url) + openOnGitHubItems(content.fileURL(path)),
      copyPathItems(url, relative: path),
    ])
  }

  /// 上のバーの PR の札のメニュー（中身を読めていなければ nil）。
  func pullRequestMenu() -> NSMenu? {
    guard let content = pullRequest.state?.content else { return nil }
    return ActionMenu.make([
      openOnGitHubItems(URL(string: content.url)) + [
        item(.editorMenuCopyBranchName) { _ in AppPasteboard.copy(content.headRefName) },
        item(.linkCopy) { _ in AppPasteboard.copy(content.url) },
      ]
    ])
  }

  /// コメントのメニュー。「コピー」は、そのコメントの中で文を選んでいなければ薄い表示にする。
  func commentMenu(_ target: PrCommentMenuTarget) -> NSMenu {
    let url = target.comment.url
    let isSubmitted = target.isOnGitHub && !target.comment.isPending
    let copy = item(.menuCopy, isEnabled: target.selectedText != nil) { _ in
      if let text = target.selectedText { AppPasteboard.copy(text) }
    }
    let link = item(.linkCopy) { _ in AppPasteboard.copy(url) }
    return ActionMenu.make([
      [copy] + (isSubmitted ? [link] + openOnGitHubItems(URL(string: url)) : [])
    ])
  }
}
