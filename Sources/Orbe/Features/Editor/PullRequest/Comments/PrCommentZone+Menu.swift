import AppKit
import OrbeEditorCore

struct PrCommentMenuTarget {
  let comment: GitHubPullRequestReview.Comment
  let isOnGitHub: Bool
  let selectedText: String?
}

extension PrCommentZone {
  func menu(at point: CGPoint, selection: ZoneMenuSelection?) -> ZoneMenu? {
    guard let (comment, isOnGitHub) = comment(at: point) else { return nil }
    let selected = selection.flatMap {
      ($0.id.base as? PrCommentTextID)?.comment == comment.id ? $0.text : nil
    }
    let target = PrCommentMenuTarget(
      comment: comment, isOnGitHub: isOnGitHub, selectedText: selected)
    return onMenu(target).map { ZoneMenu(menu: $0, includesSelection: selected != nil) }
  }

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
