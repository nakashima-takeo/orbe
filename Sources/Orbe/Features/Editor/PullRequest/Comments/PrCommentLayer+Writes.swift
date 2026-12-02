import Foundation

/// PR のコメントの層の押下と書き込み——送る前に確かめてから、スレッドへの返信と解決、自分のコメントの編集と削除、新しい
/// スレッドを PR ごとの状態へ頼む。返信・編集・新しいスレッドの本文は PR ごとの書きかけから送られ、通った書きかけは状態が消す
/// （どの層の欄も空になる・閉じる）。層が受けるのは失敗だけで、頼んだ絵の差し込みに失敗の文を出す。
extension PrCommentLayer {
  func press(_ control: PrCommentControl, in zone: PrCommentZone) {
    switch (zone.subject, control) {
    case (.thread, .collapse):
      zone.isCollapsed = true
    case (.thread, .expand):
      zone.isCollapsed = false
    case (.thread(let thread), .resolve):
      write(from: zone, replying: false) {
        state.writeReview(
          .setResolved(thread: thread.id, !thread.isResolved), completion: failed(in: zone))
      }
    case (.thread(let thread), .add):
      guard zone.composer.hasText else { return }
      reply(to: thread.id, resolve: false, from: zone)
    case (.thread(let thread), .resolveReply):
      if zone.composer.hasText {
        reply(to: thread.id, resolve: true, from: zone)
      } else {
        write(from: zone, replying: false) {
          state.writeReview(.setResolved(thread: thread.id, true), completion: failed(in: zone))
        }
      }
    case (.thread(let thread), .edit(let comment)):
      beginEdit(comment, of: thread, in: zone)
    case (.thread(let thread), .save(let comment)):
      guard zone.editors[comment]?.composer.canSubmit == true,
        thread.comments.contains(where: { $0.id == comment })
      else { return }
      write(from: zone, replying: false) {
        state.sendEdit(of: comment, in: thread.id, completion: failed(in: zone))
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

  /// スレッド `thread` のコメント `id` の編集を始める——編集の書きかけを作り（どの層にも編集の欄が出る）、この絵の編集の欄に
  /// 焦点を入れ、欄が見えるところまで最小限にスクロールする。編集の書きかけが在れば、焦点を入れるだけ。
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

  /// スレッド `thread` のコメント `id` の削除を頼む。未送信のコメントはそのまま頼み、送信済みのコメントは確認を出して、確定されたら
  /// 頼む（確定までにスレッドの状態が変わっていれば、頼むときに確かめ直す）。
  private func delete(
    _ id: String, of thread: GitHubPullRequestReview.Thread, in zone: PrCommentZone
  ) {
    guard let comment = thread.comments.first(where: { $0.id == id }), comment.canDelete,
      zone.canSend, !zone.isWriting
    else { return }
    let request = { [weak self, weak zone] in
      guard let self, let zone else { return }
      write(from: zone, replying: false) {
        self.state.deleteComment(id, in: thread.id, completion: self.failed(in: zone))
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

  /// スレッド `thread` への返信の書きかけを、レビューに積む返信として頼む。
  private func reply(to thread: String, resolve: Bool, from zone: PrCommentZone) {
    write(from: zone, replying: true) {
      state.sendReply(
        to: thread, delivery: .toPendingReview, resolve: resolve, completion: replied(in: zone))
    }
  }

  /// スレッドへの書き込みを `request` で頼む（`request` は、受け付けられたら真を返す）。同じスレッドへの書き込みが走って
  /// いれば何もしない（2 回押しても 1 回）。削除されたスレッドと、行を移している最中のスレッドへは書かない。
  private func write(from zone: PrCommentZone, replying: Bool, _ request: () -> Bool) {
    guard case .thread(let thread) = zone.subject, zone.canSend,
      !state.isWritingReview(.thread(thread.id))
    else { return }
    if replying, !isCurrentPullRequest {
      zone.failure = L10n.string(.editorPrThreadNotCurrent, language())
      return
    }
    zone.failure = nil
    let accepted = request()
    if !accepted { zone.failure = L10n.string(.editorPrThreadNotReady, language()) }
  }

  /// 通し番号 `serial` の新しいコメントの書きかけを、欄 `draft` が導いた行に新しいスレッドとして頼む。欄が行を導いた両端が、
  /// PR の今の両端でない間（diff が古い両端を見せたままのときと、PR ごとの状態がベースの付け替えを読んでから、diff が新しい
  /// 両端の本文を読み終えるまで）は、状態が受け付けず、最新の内容を読み込んでからやり直すよう告げる。書いている間は、どの層の
  /// 欄も押せない姿になる（→ `PrCommentLayer.notes(shown:)`）。
  private func send(_ serial: Int, _ draft: PrCommentPlacement) {
    let zone = draft.zone
    guard isCurrentPullRequest else {
      zone.failure = L10n.string(.editorPrThreadNotCurrent, language())
      return
    }
    zone.failure = nil
    let accepted = state.sendComment(
      serial, range: draft.range, ends: draft.ends, completion: failed(in: zone))
    if !accepted { zone.failure = L10n.string(.editorPrThreadNotReady, language()) }
  }

  /// 書き込みの結果が失敗なら、絵の差し込み `zone` に失敗の文を出す（層か差し込みが消えていれば何もしない）。
  private func failed(in zone: PrCommentZone) -> (GitHubReviewWriteResult) -> Void {
    { [weak self, weak zone] result in
      guard let self, let zone, let failure = result.failure else { return }
      zone.failure = PrPanelText.writeFailure(failure, language())
    }
  }

  /// 返信が通らなかったなら（解決だけが通らなかったときも）、絵の差し込み `zone` に失敗の文を出す。競合（未送信のレビューが
  /// 在って、すぐ公開できなかった）のときは、一般の書き込みの失敗の文を出す。
  private func replied(in zone: PrCommentZone) -> (GitHubReplyResult.Outcome) -> Void {
    { [weak self, weak zone] outcome in
      guard let self, let zone else { return }
      switch outcome {
      case .passed: return
      case .failed(let failure), .repliedOnly(let failure):
        zone.failure = PrPanelText.writeFailure(failure, language())
      case .pendingReviewExists:
        zone.failure = L10n.string(.editorPrFailedWrite, language())
      }
    }
  }
}
