import Foundation

@MainActor
protocol PullRequestCommentDraftsObserver: AnyObject {
  func pullRequestCommentDraftsDidChange(_ state: PullRequestState)
}

extension PullRequestState {
  struct CommentSpot: Equatable {
    let range: DiffLineRange
    let ends: DiffEnds
    let basis: EditorDiff.SideTexts
  }

  struct EditDraft {
    var body: String
    var comment: GitHubPullRequestReview.Comment
  }

  struct ThreadDraft {
    var thread: GitHubPullRequestReview.Thread
    let spot: CommentSpot
    var reply: String?
    var edits: [String: EditDraft] = [:]
  }

  struct CommentDraft {
    let path: String
    var body: String
    let spot: CommentSpot
  }

  struct CommentDrafts {
    var threads: [String: ThreadDraft] = [:]
    var comments: [Int: CommentDraft] = [:]
    var lastSerial = 0
  }

  struct WeakCommentDraftsObserver {
    weak var value: PullRequestCommentDraftsObserver?
  }

  func addCommentDraftsObserver(_ observer: PullRequestCommentDraftsObserver) {
    commentDraftsObservers.removeAll { $0.value == nil || $0.value === observer }
    commentDraftsObservers.append(WeakCommentDraftsObserver(value: observer))
  }

  func removeCommentDraftsObserver(_ observer: PullRequestCommentDraftsObserver) {
    commentDraftsObservers.removeAll { $0.value == nil || $0.value === observer }
  }

  nonisolated static func hasText(_ body: String) -> Bool { !body.allSatisfy(\.isWhitespace) }

  nonisolated static func editableBody(_ body: String) -> String {
    body
      .replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
      .replacingOccurrences(of: "\r", with: "\n", options: .literal)
  }

  private func notifyCommentDrafts() {
    for observer in commentDraftsObservers {
      observer.value?.pullRequestCommentDraftsDidChange(self)
    }
  }

  func writeReply(_ body: String, to thread: GitHubPullRequestReview.Thread, from spot: CommentSpot)
  {
    guard Self.hasText(body) else { return removeReply(to: thread.id) }
    guard commentDrafts.threads[thread.id]?.reply != body else { return }
    commentDrafts.threads[thread.id, default: ThreadDraft(thread: thread, spot: spot)].reply = body
    notifyCommentDrafts()
  }

  func removeReply(to thread: String) {
    guard commentDrafts.threads[thread]?.reply != nil else { return }
    commentDrafts.threads[thread]?.reply = nil
    settleThreadDraft(thread)
  }

  func beginEdit(
    of comment: GitHubPullRequestReview.Comment, in thread: GitHubPullRequestReview.Thread,
    from spot: CommentSpot
  ) {
    guard commentDrafts.threads[thread.id]?.edits[comment.id] == nil else { return }
    commentDrafts.threads[thread.id, default: ThreadDraft(thread: thread, spot: spot)]
      .edits[comment.id] = EditDraft(body: Self.editableBody(comment.body), comment: comment)
    refreshEditedComments()
    notifyCommentDrafts()
  }

  func writeEdit(_ body: String, of comment: String, in thread: String) {
    guard let edit = commentDrafts.threads[thread]?.edits[comment], edit.body != body else {
      return
    }
    commentDrafts.threads[thread]?.edits[comment]?.body = body
    notifyCommentDrafts()
  }

  func removeEdit(of comment: String, in thread: String) {
    guard commentDrafts.threads[thread]?.edits.removeValue(forKey: comment) != nil else { return }
    settleThreadDraft(thread)
  }

  private func settleThreadDraft(_ thread: String) {
    if let draft = commentDrafts.threads[thread], draft.reply == nil, draft.edits.isEmpty {
      commentDrafts.threads[thread] = nil
    }
    refreshEditedComments()
    notifyCommentDrafts()
  }

  private func refreshEditedComments() {
    let edited = Set(commentDrafts.threads.values.flatMap(\.edits.keys))
    if edited != editedComments { editedComments = edited }
  }

  func refreshThreadDrafts(from review: GitHubPullRequestReview) {
    for thread in review.threads where commentDrafts.threads[thread.id] != nil {
      commentDrafts.threads[thread.id]?.thread = thread
      for comment in thread.comments
      where commentDrafts.threads[thread.id]?.edits[comment.id] != nil {
        commentDrafts.threads[thread.id]?.edits[comment.id]?.comment = comment
      }
    }
  }

  func issueCommentSerial() -> Int {
    commentDrafts.lastSerial += 1
    return commentDrafts.lastSerial
  }

  func writeComment(_ serial: Int, path: String, body: String, from spot: CommentSpot) {
    guard Self.hasText(body) else { return removeComment(serial) }
    if let draft = commentDrafts.comments[serial] {
      guard draft.body != body else { return }
      commentDrafts.comments[serial]?.body = body
    } else {
      commentDrafts.comments[serial] = CommentDraft(path: path, body: body, spot: spot)
    }
    notifyCommentDrafts()
  }

  func removeComment(_ serial: Int) {
    guard commentDrafts.comments.removeValue(forKey: serial) != nil else { return }
    notifyCommentDrafts()
  }
}
