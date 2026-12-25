import Foundation

extension PrCommentLayer {

  func makeZone(_ thread: GitHubPullRequestReview.Thread, lines: GitHubLineRange) -> PrCommentZone {
    let draft = state.commentDrafts.threads[thread.id]
    let zone = PrCommentZone(
      subject: .thread(thread), lines: lines, fieldID: "thread:\(thread.id)",
      text: draft?.reply ?? "")
    zone.setEdits(draft?.edits ?? [:])
    zone.pendingReview = state.knownPendingReview
    zone.isCollapsed =
      thread.isResolved && !zone.composer.hasText && revealRequest?.thread != thread.id
    zone.isHighlighted = highlighted == thread.id
    show(writes, on: zone)
    zone.onPress = { [weak self] zone, control in self?.press(control, in: zone) }
    zone.onTextChange = { [weak self] zone in self?.replyDidChange(zone) }
    zone.onEditChange = { [weak self] zone, comment in self?.editDidChange(zone, comment) }
    zone.onFieldFocus = { [weak self] zone, composer, primary in
      self?.fieldFocusDidChange(zone, composer, primary: primary)
    }
    zone.onTypeset = { [weak self] zone in self?.zoneDidTypeset(zone) }
    zone.onMenu = { [weak self] target in self?.onCommentMenu?(target) }
    threads[thread.id] = zone
    return zone
  }

  func spot(ofThread id: String) -> PullRequestState.CommentSpot? {
    held[id]?.origin ?? lastPlaced[id]
  }

  private func replyDidChange(_ zone: PrCommentZone) {
    guard case .thread(let thread) = zone.subject, let spot = spot(ofThread: thread.id) else {
      return
    }
    state.writeReply(zone.composer.text, to: thread, from: spot)
  }

  private func editDidChange(_ zone: PrCommentZone, _ comment: String) {
    guard let thread = zone.threadID, let editor = zone.editors[comment] else { return }
    state.writeEdit(editor.composer.text, of: comment, in: thread)
  }

  func release(_ id: String, _ zone: PrCommentZone) -> Bool {
    guard held.removeValue(forKey: id) != nil else { return false }
    if zone.notice == .deleted {
      threads[id] = nil
      lastPlaced[id] = nil
    }
    zone.notice = nil
    zone.isLineMoving = false
    return true
  }

  @discardableResult
  func openDraft(_ range: DiffLineRange) -> Bool {
    guard let placed else { return false }
    let range = DiffRows.commentRange(range, placed.lines)
    guard commentableHunks(placed.ends)?.holds(range) == true else { return false }
    if let draft = drafts.first(where: { $0.range == range && !$0.isGone }) {
      focusAndReveal(draft.zone, draft.zone.composer)
      return true
    }
    let spot = PullRequestState.CommentSpot(range: range, ends: placed.ends, basis: placed.shown)
    let draft = makeDraft(state.issueCommentSerial(), at: spot, text: "")
    drafts.append(draft)
    onRowsChange { [weak self] in self?.focusAndReveal(draft.zone, draft.zone.composer) }
    return true
  }

  func focusAndReveal(
    _ zone: PrCommentZone, _ composer: PrCommentComposer, span: Range<CGFloat>? = nil
  ) {
    guard let surface = zone.surface else { return }
    surface.focus(composer.field)
    let span = span ?? 0..<zone.pictureHeight
    surface.reveal(zone, from: span.lowerBound, to: span.upperBound, policy: .minimal)
  }

  func closeDraft(_ zone: PrCommentZone) {
    guard let index = drafts.firstIndex(where: { $0.zone === zone }) else { return }
    drafts.remove(at: index)
    if let serial = zone.draftSerial { state.removeComment(serial) }
    onRowsChange(nil)
  }

  private func makeDraft(
    _ serial: Int, at spot: PullRequestState.CommentSpot, text: String
  ) -> PrCommentPlacement {
    let zone = PrCommentZone(
      subject: .draft(serial), lines: GitHubLineRange(spot.range), fieldID: "draft:\(serial)",
      text: text)
    let draft = PrCommentPlacement(zone: zone, origin: spot)
    show(writes, on: zone)
    zone.onPress = { [weak self] zone, control in self?.press(control, in: zone) }
    zone.onTextChange = { [weak self, weak draft] zone in
      guard let self, let draft else { return }
      state.writeComment(serial, path: path, body: zone.composer.text, from: draft.origin)
    }
    zone.onFieldFocus = { [weak self] zone, composer, primary in
      self?.fieldFocusDidChange(zone, composer, primary: primary)
    }
    return draft
  }

  func adoptDrafts() {
    let stored = state.commentDrafts
    for draft in stored.threads.values where adopts(draft) {
      _ = makeZone(draft.thread, lines: GitHubLineRange(draft.spot.range))
    }
    let comments = stored.comments.filter { adopts($0.key, $0.value) }
    guard !comments.isEmpty else { return }
    for (serial, comment) in comments {
      drafts.append(makeDraft(serial, at: comment.spot, text: comment.body))
    }
    drafts.sort { ($0.zone.draftSerial ?? 0) < ($1.zone.draftSerial ?? 0) }
  }

  private func adopts(_ draft: PullRequestState.ThreadDraft) -> Bool {
    draft.thread.path == path && threads[draft.thread.id] == nil
  }

  private func adopts(_ serial: Int, _ comment: PullRequestState.CommentDraft) -> Bool {
    comment.path == path && !drafts.contains { $0.zone.draftSerial == serial }
  }
}

extension PrCommentLayer: PullRequestCommentDraftsObserver {
  func pullRequestCommentDraftsDidChange(_ state: PullRequestState) {
    let stored = state.commentDrafts
    var changed = false
    for (id, zone) in threads {
      let draft = stored.threads[id]
      if let reply = draft?.reply {
        zone.composer.setText(reply, on: zone.surface)
      } else if zone.composer.hasText {
        zone.composer.setText("", on: zone.surface)
      }
      zone.setEdits(draft?.edits ?? [:])
      if draft == nil, zone.primaryComposer == nil, release(id, zone) { changed = true }
    }
    for draft in drafts {
      guard let serial = draft.zone.draftSerial else { continue }
      if let comment = stored.comments[serial] {
        draft.zone.composer.setText(comment.body, on: draft.zone.surface)
      } else if draft.zone.composer.hasText {
        drafts.removeAll { $0 === draft }
        changed = true
      }
    }
    let adopting =
      stored.threads.values.contains { adopts($0) }
      || stored.comments.contains { adopts($0.key, $0.value) }
    if changed || adopting { onRowsChange(nil) }
  }
}
