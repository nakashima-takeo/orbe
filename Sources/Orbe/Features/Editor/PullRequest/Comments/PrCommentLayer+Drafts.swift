import Foundation

/// PR のコメントの層と、PR ごとの書きかけ（返信・編集・新しいコメント）——書きかけを欄へ反映し（無い欄は作る）、打った本文を
/// 書き戻し、ほかの層が書いた変化を自分の欄へ合わせる。書きかけへ書くのは人が欄を打ったときだけで、書きかけを欄へ反映しても書きかけへは書き戻さない。
/// 欄の位置を書くのは書きかけを作るときだけで、行を追った結果は書かない（欄の起点から各層がその都度導く）。空白と改行だけの欄の本文
/// （開いただけの新しいコメントの欄を含む）は層だけが持ち、ほかの字が入った時点で書きかけになる。
extension PrCommentLayer {
  // MARK: - スレッド

  /// スレッド `thread` の絵の差し込みを、スレッドの書きかけ（返信の本文と編集の欄）で作る。帯と送信中の返信のボタンは、
  /// 区画の書き込みの見せ方（`writes`）から引き継ぐ。解決済みのスレッドは、畳んで出す（返信の書きかけのあるスレッドと、
  /// 開くよう頼まれたスレッドと、帯のあるスレッドは、開いて出す）。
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

  /// スレッド `id` の書きかけを作るときの欄の位置——行を追っていればその起点、そうでなければ最後に置いた所。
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

  /// 行を追っているスレッド `id` の絵の差し込み `zone` を手放す（追っていなければ false）。削除されたスレッドは、絵の差し込みごと
  /// 手放す。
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

  // MARK: - 新しいコメントの欄

  /// 並びの行の範囲 `range`（0 始まり）に付けるコメントの範囲（→ `DiffRows.commentRange`）の、終わりの行の下に新しい
  /// コメントの欄を開き、焦点を入れる（同じ範囲に送れる欄が開いていれば焦点だけ入れる）。どちらでも、欄が見えていなければ、見えるところまで最小限にスクロールする。開いた欄に焦点を入れるのは、
  /// 欄を載せた面が確定した後——それまで主だった別の欄は、そこで焦点が外れたものとして扱う。範囲の両端がコメントできる
  /// 行で、同じまとまりに入るときだけ開き（まとまりをまだ求めていない間は開かない）、開いたか焦点を入れたなら true。欄を
  /// 開く口はここだけで、行の頭の印の知らせとキー c がここを呼ぶ。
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

  /// 絵の差し込み `zone` の欄の部品 `composer` の入力欄に焦点を入れ、絵の縦の範囲 `span`（無ければ絵の全部）が見えるところまで、
  /// 最小限にスクロールする。
  func focusAndReveal(
    _ zone: PrCommentZone, _ composer: PrCommentComposer, span: Range<CGFloat>? = nil
  ) {
    guard let surface = zone.surface else { return }
    surface.focus(composer.field)
    let span = span ?? 0..<zone.pictureHeight
    surface.reveal(zone, from: span.lowerBound, to: span.upperBound, policy: .minimal)
  }

  /// 新しいコメントの欄を閉じ、その書きかけを消す（「キャンセル」・空の欄から焦点が外れた）。
  func closeDraft(_ zone: PrCommentZone) {
    guard let index = drafts.firstIndex(where: { $0.zone === zone }) else { return }
    drafts.remove(at: index)
    if let serial = zone.draftSerial { state.removeComment(serial) }
    onRowsChange(nil)
  }

  /// 通し番号 `serial` の新しいコメントの欄を、位置 `spot` に本文 `text` で作る。帯は区画の書き込みの見せ方から引き継ぐ。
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

  // MARK: - 書きかけの反映

  /// このファイルの書きかけのうち、層にまだ無いものを欄にする——スレッドの書きかけは絵の差し込みを作り
  /// （置けるかは並びが決め、置けなければ書きかけの欄の位置から行を追う）、新しいコメントは書きかけの欄の位置に欄を開く。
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

/// ほかの層（か状態）が書いた変化を自分の欄へ合わせる。
/// 返信の欄は、本文を置く。空白と改行のほかの字がある欄の書きかけが消えたら、その欄を空にする。編集の欄は、編集の書きかけに
/// 合わせて出し入れし、本文を置く。行を追っている絵は、スレッドの書きかけが無くなって焦点も無ければ手放す。
/// 新しいコメントの欄は、本文を置く。空白と改行のほかの字がある欄の書きかけが消えていれば、閉じる（送った・キャンセルした・ほかの場所で空にした）。
/// 層にまだ無い書きかけがあれば、並びを置き直させて欄にする。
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
