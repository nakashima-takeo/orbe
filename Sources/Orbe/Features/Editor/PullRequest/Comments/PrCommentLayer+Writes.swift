import Foundation

extension PrCommentLayer {
  func press(_ control: PrCommentControl, in zone: PrCommentZone) {
    switch (zone.subject, control) {
    case (.thread, .collapse):
      zone.isCollapsed = true
    case (.thread, .expand):
      zone.isCollapsed = false
    case (.thread(let thread), .resolve):
      write(from: zone, stacking: false) {
        state.writeReview(
          .setResolved(thread: thread.id, !thread.isResolved), completion: failed(for: zone.target))
      }
    case (.thread(let thread), .reply(let delivery, let resolve)):
      guard zone.composer.hasText else { return }
      reply(to: thread, delivery: delivery, resolve: resolve, from: zone, control: control)
    case (.thread(let thread), .edit(let comment)):
      beginEdit(comment, of: thread, in: zone)
    case (.thread(let thread), .save(let comment)):
      guard zone.editors[comment]?.composer.canSubmit == true,
        thread.comments.contains(where: { $0.id == comment })
      else { return }
      write(from: zone, stacking: false) {
        state.sendEdit(of: comment, in: thread.id, completion: failed(for: zone.target))
      }
    case (.thread(let thread), .cancelEdit(let comment)):
      guard !zone.isWriting else { return }
      state.removeEdit(of: comment, in: thread.id)
    case (.thread(let thread), .delete(let comment)):
      delete(comment, of: thread, in: zone)
    case (.draft(let serial), .add):
      guard zone.composer.hasText, !zone.isWriting, zone.canSend,
        let draft = drafts.first(where: { $0.zone === zone })
      else { return }
      send(serial, draft)
    case (.draft, .cancel):
      guard !zone.isWriting else { return }
      closeDraft(zone)
    default: return
    }
  }

  private func beginEdit(
    _ id: String, of thread: GitHubPullRequestReview.Thread, in zone: PrCommentZone
  ) {
    guard let comment = thread.comments.first(where: { $0.id == id }), comment.canEdit,
      zone.canSend, !zone.isWriting, let spot = spot(ofThread: thread.id)
    else { return }
    state.beginEdit(of: comment, in: thread, from: spot)
    guard let composer = zone.editors[id]?.composer else { return }
    focusAndReveal(zone, composer, span: zone.commentSpans[id])
  }

  private func delete(
    _ id: String, of thread: GitHubPullRequestReview.Thread, in zone: PrCommentZone
  ) {
    guard let comment = thread.comments.first(where: { $0.id == id }), comment.canDelete,
      zone.canSend, !zone.isWriting
    else { return }
    let request = { [weak self, weak zone] in
      guard let self, let zone else { return }
      write(from: zone, stacking: false) {
        self.state.deleteComment(id, in: thread.id, completion: self.failed(for: zone.target))
      }
    }
    guard !comment.isPending else { return request() }
    let language = language()
    let delete = L10n.string(.editorPrCommentDelete, language)
    onConfirm(
      EditorConfirmContent(
        title: L10n.string(.editorPrCommentDeleteTitle, language),
        message: L10n.string(.editorPrCommentDeleteMessage, language), confirmTitle: delete,
        label: delete), request)
  }

  private func reply(
    to thread: GitHubPullRequestReview.Thread, delivery: GitHubReplyDelivery, resolve: Bool,
    from zone: PrCommentZone, control: PrCommentControl
  ) {
    let focused = zone.composer.isPrimary
    write(from: zone, stacking: delivery == .toPendingReview) {
      writes.setSendingReply(control, to: thread.id)
      let accepted = state.sendReply(
        to: thread.id, delivery: delivery, resolve: resolve,
        completion: replied(to: thread.id, delivery: delivery, focused: focused))
      if !accepted { writes.setSendingReply(nil, to: thread.id) }
      return accepted
    }
  }

  private func write(from zone: PrCommentZone, stacking: Bool, _ request: () -> Bool) {
    guard case .thread(let thread) = zone.subject, zone.canSend,
      !state.isWritingReview(.thread(thread.id))
    else { return }
    if stacking, !isCurrentPullRequest {
      writes.setBand(.failure(L10n.string(.editorPrThreadNotCurrent, language())), of: zone.target)
      return
    }
    writes.setBand(nil, of: zone.target)
    let accepted = request()
    if !accepted {
      writes.setBand(.failure(L10n.string(.editorPrThreadNotReady, language())), of: zone.target)
    }
  }

  private func send(_ serial: Int, _ draft: PrCommentPlacement) {
    let target = PullRequestState.ReviewTarget.comment(serial)
    guard isCurrentPullRequest else {
      writes.setBand(.failure(L10n.string(.editorPrThreadNotCurrent, language())), of: target)
      return
    }
    writes.setBand(nil, of: target)
    let accepted = state.sendComment(
      serial, range: draft.range, ends: draft.ends, completion: failed(for: target))
    if !accepted {
      writes.setBand(.failure(L10n.string(.editorPrThreadNotReady, language())), of: target)
    }
  }

  private func failed(
    for target: PullRequestState.ReviewTarget
  ) -> (GitHubReviewWriteResult) -> Void {
    let (writes, language) = (writes, language)
    return { result in
      guard let failure = result.failure else { return }
      writes.receive(.failure(PrPanelText.writeFailure(failure, language())), for: target)
    }
  }

  private func replied(
    to thread: String, delivery: GitHubReplyDelivery, focused: Bool
  ) -> (GitHubReplyResult.Outcome) -> Void {
    let (writes, language) = (writes, language)
    return { [weak self, weak state] outcome in
      writes.setSendingReply(nil, to: thread)
      let language = language()
      let band: PrCommentBand
      switch outcome {
      case .passed: return
      case .repliedOnly(let failure):
        guard let state,
          state.review?.threads.first(where: { $0.id == thread })?.isResolved != true
        else { return }
        band = .failure(
          L10n.format(
            delivery == .published
              ? .editorPrThreadPublishedNotResolved : .editorPrThreadAddedNotResolved,
            language, PrPanelText.writeFailure(failure, language)))
      case .failed(let failure):
        band = .failure(PrPanelText.writeFailure(failure, language))
      case .pendingReviewExists:
        band = .conflict
      }
      writes.receive(band, for: .thread(thread))
      if case .repliedOnly = outcome { return }
      guard focused, let self, let zone = threads[thread] else { return }
      restoreFocus(to: zone)
    }
  }

  func show(_ writes: PrCommentWrites, on zone: PrCommentZone) {
    zone.band = writes.bands[zone.target]
    if let thread = zone.threadID { zone.sendingReply = writes.sendingReplies[thread] }
  }

  func followWrites() {
    writes.onChange = { [weak self] target in self?.writesDidChange(target) }
  }

  private func writesDidChange(_ target: PullRequestState.ReviewTarget) {
    let zone: PrCommentZone? =
      switch target {
      case .thread(let id): threads[id]
      case .comment(let serial): drafts.first { $0.zone.draftSerial == serial }?.zone
      case .submission: nil
      }
    if let zone { show(writes, on: zone) }
  }

  private func restoreFocus(to zone: PrCommentZone) {
    onRowsChange { [weak self, weak zone] in
      guard let self, let zone, let surface = zone.surface, !zone.isWriting,
        threads.values.contains(where: { $0 === zone }), let stack,
        stack.keySurface === surface, stack.isBodyPrimary
      else { return }
      surface.focus(zone.composer.field)
    }
  }
}
