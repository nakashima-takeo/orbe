import AppKit
import OrbeEditorCore

/// 右クリックしたコメント 1 件（スレッドの最初のコメントか、返信）。
struct PrCommentMenuTarget {
  let comment: GitHubPullRequestReview.Comment
  /// GitHub に在る（削除されて、書きかけの編集か返信のために絵に残っているコメントは偽）。
  let isOnGitHub: Bool
  /// このコメントの中で選んでいる文（無ければ nil）。
  let selectedText: String?
}

extension PrCommentZone {
  /// 点 `point` のコメントのメニュー。コメントの上でない所（頭の行・コメントとコメントの間・返信欄の周り・帯・箱の外と、畳んだ
  /// スレッド・新しいコメントの欄の全体）では nil。選んでいる文は、このコメントのものなら、点が選択の上でなくても対象に入る。
  func menu(at point: CGPoint, selection: ZoneMenuSelection?) -> ZoneMenu? {
    guard let (comment, isOnGitHub) = comment(at: point) else { return nil }
    let selected = selection.flatMap {
      ($0.id.base as? PrCommentTextID)?.comment == comment.id ? $0.text : nil
    }
    let target = PrCommentMenuTarget(
      comment: comment, isOnGitHub: isOnGitHub, selectedText: selected)
    return onMenu(target).map { ZoneMenu(menu: $0, includesSelection: selected != nil) }
  }

  /// 点 `point` のコメントと、GitHub に在るか（コメントの上でなければ nil）。
  private func comment(at point: CGPoint) -> (GitHubPullRequestReview.Comment, isOnGitHub: Bool)? {
    guard case .thread(let thread) = subject, boxSpan.contains(point.x),
      let id = commentSpans.first(where: { $0.value.contains(point.y) })?.key
    else { return nil }
    if let comment = thread.comments.first(where: { $0.id == id }) {
      return (comment, notice != .deleted)
    }
    return editors[id].map { ($0.comment, false) }
  }
}
