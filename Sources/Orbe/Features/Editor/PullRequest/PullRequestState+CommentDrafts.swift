import Foundation

/// コメントの書きかけの変化を受ける者（PR の diff のコメントの層）。中身の変化（`PullRequestStateObserver`）とは別に知らせる
/// ——打鍵のたびに、PR のパネルの一覧の行を作り直させない。
@MainActor
protocol PullRequestCommentDraftsObserver: AnyObject {
  func pullRequestCommentDraftsDidChange(_ state: PullRequestState)
}

/// コメントの書きかけ——PR の diff のスレッドへの返信・自分のコメントの編集・新しいコメントの、まだ送っていない本文と欄の
/// 位置。PR ごとに 1 つで、どのコメントの層も同じものを読み書きするので、diff を閉じても・連が替わっても残り、同じ PR の diff を
/// 2 か所で開いていれば両方に同じ書きかけが出る。アプリを終えると消える。空白と改行だけの返信と新しいコメントの本文は
/// 書きかけとして持たない（欄が空なのと同じ）。編集の書きかけは、「編集」で作り、保存が通るかキャンセルするまで持つ（本文を空に
/// しても持つ）。持っている書きかけは、そのファイルの diff を開けば欄に出る（置ける行が無いときを除く）。欄の位置は書きかけを
/// 作ったときの値で、作った後は書き換えない——push の後にどの行へ移るか・行が無くなったかは、各層が、この位置から自分が
/// 見せている両端へその都度導く（古い両端を見せている層が、新しい両端で数えた位置を壊さない）。知らせるのは書きかけの追加と
/// 削除と本文の変化だけ。
extension PullRequestState {
  /// 書きかけの欄の位置——行の範囲（0 始まり）と、その行を数えた diff の両端と両側の本文（ほかの両端での行を導くのに使う）。
  struct CommentSpot: Equatable {
    let range: DiffLineRange
    let ends: DiffEnds
    let basis: EditorDiff.SideTexts
  }

  /// コメントの編集の書きかけ。コメントの値は最後に読めたもの（GitHub から消えたコメントも、編集の欄を残す）。
  struct EditDraft {
    var body: String
    var comment: GitHubPullRequestReview.Comment
  }

  /// スレッドの書きかけ——返信の本文（空白と改行のほかの字が在るときだけ）と、編集の書きかけ（コメントの id ごと）。どちらかが
  /// 在る間だけ在る。スレッドの値は最後に読めたもの（GitHub から消えたスレッドも、開き直した diff に描く）。位置は、この
  /// 書きかけを作ったときにスレッドが置かれていた位置。
  struct ThreadDraft {
    var thread: GitHubPullRequestReview.Thread
    let spot: CommentSpot
    var reply: String?
    var edits: [String: EditDraft] = [:]
  }

  /// 新しいコメントの書きかけ。位置は欄を開いた位置。
  struct CommentDraft {
    let path: String
    var body: String
    let spot: CommentSpot
  }

  struct CommentDrafts {
    /// スレッドの id → スレッドの書きかけ。
    var threads: [String: ThreadDraft] = [:]
    /// 通し番号 → 新しいコメントの書きかけ。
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

  /// 本文 `body` に、空白と改行のほかの字がある（書きかけとして持つ）。
  nonisolated static func hasText(_ body: String) -> Bool { !body.allSatisfy(\.isWhitespace) }

  /// 編集の欄に入れる本文——GitHub が返した本文 `body` の改行を LF に揃えたもの（入力欄は行を LF だけで数える）。欄の
  /// 本文が変わったかも、これと比べる（改行の字の違いだけの書き込みを出さない）。
  nonisolated static func editableBody(_ body: String) -> String {
    body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
  }

  private func notifyCommentDrafts() {
    for observer in commentDraftsObservers {
      observer.value?.pullRequestCommentDraftsDidChange(self)
    }
  }

  // MARK: - スレッド

  /// スレッド `thread` への返信の本文を `body` にする。スレッドの書きかけが無ければ、位置 `spot` で作る。在れば本文だけを
  /// 書き換える（位置とスレッドの値には触れない）。空白と改行だけなら返信の本文を消す。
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

  /// スレッド `thread` のコメント `comment` の編集の書きかけを、今の本文（改行を LF に揃えたもの）で作る。スレッドの
  /// 書きかけが無ければ、位置 `spot` で作る。編集の書きかけが在れば何もしない。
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

  /// スレッド `thread` のコメント `comment` の編集の本文を `body` にする（編集の書きかけが無ければ何もしない。空にしても
  /// 書きかけは残る）。
  func writeEdit(_ body: String, of comment: String, in thread: String) {
    guard let edit = commentDrafts.threads[thread]?.edits[comment], edit.body != body else {
      return
    }
    commentDrafts.threads[thread]?.edits[comment]?.body = body
    notifyCommentDrafts()
  }

  /// スレッド `thread` のコメント `comment` の編集の書きかけを消す（「キャンセル」・保存が通った・そのコメントの削除が
  /// 通った）。
  func removeEdit(of comment: String, in thread: String) {
    guard commentDrafts.threads[thread]?.edits.removeValue(forKey: comment) != nil else { return }
    settleThreadDraft(thread)
  }

  /// スレッド `thread` の書きかけから返信か編集を消した後——返信も編集も無くなっていれば書きかけごと消し、変化を知らせる。
  private func settleThreadDraft(_ thread: String) {
    if let draft = commentDrafts.threads[thread], draft.reply == nil, draft.edits.isEmpty {
      commentDrafts.threads[thread] = nil
    }
    refreshEditedComments()
    notifyCommentDrafts()
  }

  /// 編集の書きかけがあるコメントの集まり（`editedComments`）を、書きかけに合わせる。
  private func refreshEditedComments() {
    let edited = Set(commentDrafts.threads.values.flatMap(\.edits.keys))
    if edited != editedComments { editedComments = edited }
  }

  /// 読めたレビューのやりとり `review` の値で、スレッドの書きかけが持つスレッドの値と、編集の書きかけが持つコメントの値を
  /// 差し替える（読めなかったスレッドとコメントは最後の値のまま）。
  func refreshThreadDrafts(from review: GitHubPullRequestReview) {
    for thread in review.threads where commentDrafts.threads[thread.id] != nil {
      commentDrafts.threads[thread.id]?.thread = thread
      for comment in thread.comments
      where commentDrafts.threads[thread.id]?.edits[comment.id] != nil {
        commentDrafts.threads[thread.id]?.edits[comment.id]?.comment = comment
      }
    }
  }

  // MARK: - 新しいコメント

  /// 新しいコメントの欄の通し番号を 1 つ出す（欄を開いたとき。空白と改行のほかの字が入るまで書きかけは持たない）。
  func issueCommentSerial() -> Int {
    commentDrafts.lastSerial += 1
    return commentDrafts.lastSerial
  }

  /// 通し番号 `serial` の新しいコメントの本文を `body` にする。書きかけが無ければ、ファイル `path` の位置 `spot` で作る。在れば
  /// 本文だけを書き換える。空白と改行だけなら書きかけを消す。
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
