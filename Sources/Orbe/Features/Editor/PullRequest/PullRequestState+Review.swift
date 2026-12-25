import Foundation

extension PullRequestState {
  enum ReviewTarget: Hashable {
    case thread(String)
    case comment(Int)
    case submission
  }

  struct ReviewWrite {
    let target: ReviewTarget?
    let send:
      (
        _ pendingReview: String?,
        _ answered: @escaping (_ pendingReview: String?, _ finish: @escaping () -> Void) -> Void
      ) -> Void
  }

  func threads(at head: String) -> [GitHubPullRequestReview.Thread]? {
    guard let review, review.headCommit == head else { return nil }
    return review.threads
  }

  func agreesOnRename(of path: String, _ ends: DiffEnds) -> Bool {
    Self.agreesOnRename(of: path, changedFiles, ends)
  }

  nonisolated static func agreesOnRename(
    of path: String, _ files: PrChangedFiles, _ ends: DiffEnds
  ) -> Bool {
    (files.change(of: path) == .renamed) == (ends.renames[path] != nil)
  }

  var diffEnds: DiffEnds? {
    guard case .ready(_, let ends) = bounds, ends.head == content?.headCommit else { return nil }
    return ends
  }

  func isWritingReview(_ target: ReviewTarget) -> Bool { reviewWriteTargets.contains(target) }

  struct KnownPendingReview: Equatable {
    let comments: Int?
  }

  var knownPendingReview: KnownPendingReview? {
    guard let id = pendingReviewID else { return nil }
    let read = review?.pendingReview
    return KnownPendingReview(comments: read?.id == id ? read?.commentCount : nil)
  }

  var isReviewAligned: Bool {
    guard let content, let review, let ends = diffEnds else { return false }
    return content.headCommit == review.headCommit && ends.head == review.headCommit
  }

  @discardableResult
  func writeReview(
    _ write: GitHubReviewWrite, completion: @escaping (GitHubReviewWriteResult) -> Void
  ) -> Bool {
    enqueueReview(write, target: Self.target(of: write), completion: completion)
  }

  @discardableResult
  func writeReview(
    _ reply: GitHubReply, completion: @escaping (GitHubReplyResult.Outcome) -> Void
  ) -> Bool {
    enqueue(
      target: .thread(reply.thread),
      { source, nodeID, pendingReview, reviewedCommit, answered in
        source.reply(reply, nodeID, pendingReview, reviewedCommit, answered)
      }, after: \.pendingReview, completion: { completion($0.outcome) })
  }

  @discardableResult
  func sendReply(
    to thread: String, delivery: GitHubReplyDelivery, resolve: Bool,
    completion: @escaping (GitHubReplyResult.Outcome) -> Void
  ) -> Bool {
    guard let body = commentDrafts.threads[thread]?.reply else { return false }
    let reply = GitHubReply(thread: thread, body: body, delivery: delivery, resolve: resolve)
    return writeReview(reply) { [weak self] outcome in
      switch outcome {
      case .passed, .repliedOnly: self?.removeReply(to: thread)
      case .failed, .pendingReviewExists: break
      }
      completion(outcome)
    }
  }

  @discardableResult
  func sendEdit(
    of comment: String, in thread: String,
    completion: @escaping (GitHubReviewWriteResult) -> Void
  ) -> Bool {
    guard let edit = commentDrafts.threads[thread]?.edits[comment] else { return false }
    let write = GitHubReviewWrite.updateComment(comment, body: edit.body)
    return enqueueReview(write, target: .thread(thread)) { [weak self] result in
      if result.failure == nil { self?.removeEdit(of: comment, in: thread) }
      completion(result)
    }
  }

  @discardableResult
  func deleteComment(
    _ comment: String, in thread: String, completion: @escaping (GitHubReviewWriteResult) -> Void
  ) -> Bool {
    enqueueReview(.deleteComment(comment), target: .thread(thread)) { [weak self] result in
      if result.failure == nil { self?.removeEdit(of: comment, in: thread) }
      completion(result)
    }
  }

  @discardableResult
  func sendComment(
    _ serial: Int, range: DiffLineRange, ends: DiffEnds,
    completion: @escaping (GitHubReviewWriteResult) -> Void
  ) -> Bool {
    guard let draft = commentDrafts.comments[serial], ends == diffEnds else { return false }
    let write = GitHubReviewWrite.addThread(
      path: draft.path, lines: GitHubLineRange(range), commit: ends.head, body: draft.body)
    return enqueueReview(write, target: .comment(serial)) { [weak self] result in
      if result.failure == nil { self?.removeComment(serial) }
      completion(result)
    }
  }

  private func enqueueReview(
    _ write: GitHubReviewWrite, target: ReviewTarget?,
    completion: @escaping (GitHubReviewWriteResult) -> Void
  ) -> Bool {
    if case .addThread(_, _, let commit, _) = write, commit != review?.headCommit { return false }
    if case .submit = write, !isReviewAligned { return false }
    return enqueue(
      target: target,
      { source, nodeID, pendingReview, reviewedCommit, answered in
        source.writeReview(write, nodeID, pendingReview, reviewedCommit, answered)
      }, after: \.pendingReview, completion: completion)
  }

  private func enqueue<Answer>(
    target: ReviewTarget?,
    _ send:
      @escaping (
        _ source: PullRequestSource, _ nodeID: String, _ pendingReview: String?,
        _ reviewedCommit: String, _ answered: @escaping (Answer) -> Void
      ) -> Void,
    after: @escaping (Answer) -> String?, completion: @escaping (Answer) -> Void
  ) -> Bool {
    guard let content, let review else { return false }
    if let target {
      guard !reviewWriteTargets.contains(target) else { return false }
      reviewWriteTargets.insert(target)
    }
    let (source, nodeID, reviewedCommit) = (source, content.nodeID, review.headCommit)
    reviewWrites.append(
      ReviewWrite(target: target) { pendingReview, answered in
        send(source, nodeID, pendingReview, reviewedCommit) { answer in
          answered(after(answer)) { completion(answer) }
        }
      })
    sendNextReviewWrite()
    notify()
    return true
  }

  func readReview() {
    guard isWatched else {
      readReviewAgain = false
      return finishReviewReadWaiters()
    }
    guard !isReadingReview else {
      readReviewAgain = true
      return
    }
    isReadingReview = true
    let order = issueOrder()
    source.review(key.id) { [weak self] result in
      guard let self else { return }
      isReadingReview = false
      if order > reviewWrittenOrder {
        reviewAnsweredOrder = order
        switch result {
        case .success(let read):
          review = read
          refreshThreadDrafts(from: read)
          reviewOrder = order
          reviewFailure = nil
          pendingReviewID = read.pendingReview?.id
        case .failure(let reason): reviewFailure = reason
        }
        finishReviewReadWaiters()
      }
      if readReviewAgain {
        readReviewAgain = false
        readReview()
      }
      alignHeads()
      notify()
    }
  }

  private static func target(of write: GitHubReviewWrite) -> ReviewTarget? {
    switch write {
    case .addThread, .updateComment, .deleteComment: nil
    case .setResolved(let thread, _): .thread(thread)
    case .submit: .submission
    }
  }

  private func sendNextReviewWrite() {
    guard !isSendingReviewWrite, let next = reviewWrites.first else { return }
    isSendingReviewWrite = true
    next.send(pendingReviewID) { [weak self] pendingReview, finish in
      guard let self else { return }
      pendingReviewID = pendingReview
      reviewWrittenOrder = issueOrder()
      reviewReadWaiters.append { [weak self] in self?.finishReviewWrite(finish) }
      readReview()
    }
  }

  private func finishReviewWrite(_ finish: () -> Void) {
    let done = reviewWrites.removeFirst()
    isSendingReviewWrite = false
    if let target = done.target { reviewWriteTargets.remove(target) }
    notify()
    finish()
    sendNextReviewWrite()
  }

  private func finishReviewReadWaiters() {
    let waiters = reviewReadWaiters
    reviewReadWaiters = []
    for waiter in waiters { waiter() }
  }
}
