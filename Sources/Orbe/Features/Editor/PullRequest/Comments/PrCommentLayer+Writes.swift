import Foundation

/// PR のコメントの層の押下と書き込み——送る前に確かめてから、スレッドへの返信と解決、自分のコメントの編集と削除、新しい
/// スレッドを PR ごとの状態へ頼む。返信・編集・新しいスレッドの本文は PR ごとの書きかけから送られ、通った書きかけは状態が消す
/// （どの層の欄も空になる・閉じる）。層は結果を、頼んだ絵の差し込みの帯に出し、区画の書き込みの見せ方（`writes`）に覚える
/// ——層を手放した後に届いた結果は、作り直した層が出す。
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

  /// スレッド `thread` への返信の書きかけを、届け方 `delivery` で頼む（`resolve` なら続けて解決する）。押したボタン `control` を、
  /// 頼む前に送信中の返信のボタンにし、受け付けられなければ外す（答えが頼む中で返っても、外した後に置き直さない）。押した時点で
  /// 返信欄にフォーカスが在れば、結果を受けたときに戻す（→ `replied`）。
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

  /// スレッドへの書き込みを `request` で頼む（`request` は、受け付けられたら真を返す）。同じスレッドへの書き込みが走って
  /// いれば何もしない（2 回押しても 1 回）。削除されたスレッドと、行を移している最中のスレッドへは書かない。未送信のレビューに
  /// 積む書き込み（`stacking`）は、この PR が今の open の PR でない間は書かずに、PR のブランチの
  /// worktree か GitHub で送るよう告げる。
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

  /// 通し番号 `serial` の新しいコメントの書きかけを、欄 `draft` が導いた行に新しいスレッドとして頼む。欄が行を導いた両端が、
  /// PR の今の両端でない間（diff が古い両端を見せたままのときと、PR ごとの状態がベースの付け替えを読んでから、diff が新しい
  /// 両端の本文を読み終えるまで）は、状態が受け付けず、最新の内容を読み込んでからやり直すよう告げる。書いている間は、どの層の
  /// 欄も押せない姿になる（→ `PrCommentLayer.notes(shown:lines:)`）。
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

  /// 書き込みの結果が失敗なら、対象 `target` の失敗の帯を、区画の書き込みの見せ方へ届ける（層を手放していても届き、区画を
  /// 畳んでいれば差分の並びが開く）。
  private func failed(
    for target: PullRequestState.ReviewTarget
  ) -> (GitHubReviewWriteResult) -> Void {
    let (writes, language) = (writes, language)
    return { result in
      guard let failure = result.failure else { return }
      writes.receive(.failure(PrPanelText.writeFailure(failure, language())), for: target)
    }
  }

  /// スレッド `thread` への届け方 `delivery` の返信の結果を、区画の書き込みの見せ方へ届ける（層を手放していても届き、区画を
  /// 畳んでいれば差分の並びが開く）——送信中の返信のボタンを外し、通らなかったら失敗の帯、競合なら競合の帯を出す。解決だけが
  /// 通らなかったときは、読み直した後のスレッドがまだ未解決なら（時間切れで、解決が実は届いていたのでなければ）、返信が届いた
  /// 旨と解決の失敗の文を帯に出す。返信が通らなかったとき（競合を含む）に、押した時点で返信欄にフォーカスが在った（`focused`）
  /// なら、この層がまだスレッドを出していれば欄へ戻す（→ `restoreFocus`）。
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

  /// 区画の書き込みの見せ方 `writes` の、絵の差し込み `zone` の対象の帯と送信中の返信のボタンを、差し込みへ写す。
  func show(_ writes: PrCommentWrites, on zone: PrCommentZone) {
    zone.band = writes.bands[zone.target]
    if let thread = zone.threadID { zone.sendingReply = writes.sendingReplies[thread] }
  }

  /// 区画の書き込みの見せ方の変化を、絵の差し込みへ写すようにする。
  func followWrites() {
    writes.onChange = { [weak self] target in self?.writesDidChange(target) }
  }

  /// 区画の書き込みの見せ方の、対象 `target` の帯か送信中の返信のボタンが変わった——この層がその対象の絵の差し込みを出して
  /// いれば写す。
  private func writesDidChange(_ target: PullRequestState.ReviewTarget) {
    let zone: PrCommentZone? =
      switch target {
      case .thread(let id): threads[id]
      case .comment(let serial): drafts.first { $0.zone.draftSerial == serial }?.zone
      case .submission: nil
      }
    if let zone { show(writes, on: zone) }
  }

  /// 返信が通らなかった絵の差し込み `zone` の返信欄へ、面が差し込みの並びを置き直した後にフォーカスを戻す。送信中に欄を絵から
  /// 外したので、フォーカスは差分の面の本文へ移っている。欄が絵に戻っていて、面の並びのキーの行き先がまだ欄の面で、並びの主が
  /// その面の本文にあるときだけ戻す——送信中に利用者がほかの区画・ほかの入力欄・並びの絵の文へ移っていれば、奪わない（去る欄の
  /// 変換中の字を確定させ、空の新しいコメントの欄を閉じる）。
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
