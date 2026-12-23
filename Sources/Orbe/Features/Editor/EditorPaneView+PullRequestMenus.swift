import AppKit

/// PR のコメントの右クリックのメニュー。項目は、右クリックした時点のコメントと選んでいる文を対象に持つ（メニューを開いている
/// 間にコメントが替わっても、別のものに効かない）。
extension EditorPaneView {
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
