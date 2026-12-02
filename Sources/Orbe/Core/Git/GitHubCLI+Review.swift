import Foundation

/// PR のレビューのやりとりの読み取りと書き込み。問い合わせ先はリポジトリ名と node ID で決まるので、作業ディレクトリは
/// リポジトリに依らない。どれもメインスレッドで返る。
extension GitHubCLI {
  /// PR 1 件のレビューのやりとりを、一時点のものとして揃えて読む。スレッドは全件をページングして読む。ページの間に push が
  /// 入ったら（PR の先頭のコミットが 1 ページ目と違えば）、最初から読み直す。読み直しは 1 回までで、なお違えば失敗（理由は
  /// 空）。途中のページの失敗は全体の失敗。
  func pullRequestReview(
    _ id: GitHubItemID,
    completion: @escaping (Result<GitHubPullRequestReview, GitHubFailure>) -> Void
  ) {
    queue.async {
      let result: Result<GitHubPullRequestReview, GitHubFailure> =
        self.resolveGh().map { gh in
          for _ in 0..<2 {
            switch ReviewRead(cli: self, gh: gh, id: id).read() {
            case .read(let review): return .success(review)
            case .failed(let failure): return .failure(failure)
            case .moved: continue
            }
          }
          return .failure(.reason(""))
        } ?? .failure(.reason(""))
      DispatchQueue.main.async { completion(result) }
    }
  }

  /// レビューへの書き込み 1 つを、PR `nodeID` に送る。`pendingReview` は送る前に分かっている自分の未送信のレビュー。
  /// `reviewedCommit` は、利用者が見ていたレビューのやりとりを読んだ時点の PR の先頭のコミット。書き込みが何回の呼び出しに
  /// なるかは `GitHubReviewWriting` が決める。
  func writeReview(
    _ write: GitHubReviewWrite, pullRequest nodeID: String, pendingReview: String?,
    reviewedCommit: String, completion: @escaping (GitHubReviewWriteResult) -> Void
  ) {
    queue.async {
      let result =
        self.resolveGh().map { gh in
          GitHubReviewWriting(
            cli: self, gh: gh, pullRequest: nodeID, pendingReview: pendingReview,
            reviewedCommit: reviewedCommit
          ).write(write)
        } ?? GitHubReviewWriteResult(pendingReview: pendingReview, failure: .reason(""))
      DispatchQueue.main.async { completion(result) }
    }
  }
}

/// レビューへの書き込み。新しいスレッドと返信は、未送信のレビューに積む。ほかは、その場で反映される。
enum GitHubReviewWrite: Equatable {
  /// 行の範囲 `lines` に新しいスレッドを付ける。`commit` は、行の番号を数えた diff の PR の先頭のコミット。未送信のレビューが
  /// 無ければ、作るレビューをこのコミットに結ぶ。在れば使わない（足すスレッドの入力にコミットの欄が無く、行は GitHub が
  /// 決めるコミットの diff の行として読まれる）。
  case addThread(path: String, lines: GitHubLineRange, commit: String, body: String)
  /// スレッドに返信する。`resolve` なら、返信が通った後にスレッドを解決する。
  case reply(thread: String, body: String, resolve: Bool)
  /// スレッドを解決する（偽なら解決を取り消す）。
  case setResolved(thread: String, Bool)
  /// レビューを送信する（未送信のコメントがあれば、まとめて公開する）。`body` が空なら全体へのコメントを付けない。
  /// 未送信のレビューが無ければ、作って送るレビューを、レビューのやりとりを読んだ時点の先頭のコミットに結ぶ（承認を、
  /// 利用者が見ていないコミットに付けない）。在れば、送信の入力にコミットの欄が無いので結ばない。
  case submit(GitHubReviewEvent, body: String)
  /// コメントの本文を `body` に書き換える（未送信のコメントも、送信済みのコメントも）。
  case updateComment(String, body: String)
  /// コメントを削除する。
  case deleteComment(String)
}

/// レビューへの書き込みの結果。
struct GitHubReviewWriteResult: Equatable {
  /// 書き込みの後の自分の未送信のレビュー（分かった限り。送信が通れば nil）。
  let pendingReview: String?
  /// 通らなかった呼び出しがあれば、その失敗の種類。失敗した呼び出しより後の呼び出しは送らない。
  let failure: GitHubFailure?
  /// 返信の呼び出しが通ったか（「解決して返信」で、解決だけが通らなかったときも真）。
  let replied: Bool

  init(pendingReview: String?, failure: GitHubFailure?, replied: Bool = false) {
    self.pendingReview = pendingReview
    self.failure = failure
    self.replied = replied
  }
}

/// 書き込み 1 つを、GraphQL の mutation の呼び出しに分けて順に送る。未送信のレビューがあればその ID を名指しする。無いときの
/// スレッドの追加は、レビューの作成と最初のスレッドを 1 回の呼び出しで送る（スレッドが通らなければ、空の未送信のレビューを
/// GitHub に残さない）。無いときの返信は、レビューを作ってから返信する。
struct GitHubReviewWriting {
  let cli: GitHubCLI
  let gh: String
  let pullRequest: String
  let pendingReview: String?
  let reviewedCommit: String

  func write(_ write: GitHubReviewWrite) -> GitHubReviewWriteResult {
    switch write {
    case .addThread(let path, let lines, let commit, let body):
      let thread = GitHubReviewMutation.Thread(path: path, lines: lines, body: body)
      guard let review = pendingReview else {
        return finish(
          send(.createReview(pullRequest: pullRequest, commit: commit, thread: thread)).map { $0 },
          else: nil)
      }
      return finish(send(.addThread(review: review, thread)).map { _ in review }, else: review)
    case .reply(let thread, let body, let resolve):
      let review: String
      if let pendingReview {
        review = pendingReview
      } else {
        switch send(.createReview(pullRequest: pullRequest, commit: reviewedCommit, thread: nil)) {
        case .failure(let failure):
          return GitHubReviewWriteResult(pendingReview: nil, failure: failure)
        case .success(let created): review = created
        }
      }
      if case .failure(let failure) = send(.reply(thread: thread, review: review, body: body)) {
        return GitHubReviewWriteResult(pendingReview: review, failure: failure)
      }
      guard resolve else {
        return GitHubReviewWriteResult(pendingReview: review, failure: nil, replied: true)
      }
      let resolved = finish(
        send(.setResolved(thread: thread, true)).map { _ in review }, else: review)
      return GitHubReviewWriteResult(
        pendingReview: resolved.pendingReview, failure: resolved.failure, replied: true)
    case .setResolved(let thread, let resolved):
      return finish(
        send(.setResolved(thread: thread, resolved)).map { _ in pendingReview },
        else: pendingReview)
    case .submit(let event, let body):
      let mutation: GitHubReviewMutation =
        if let review = pendingReview {
          .submit(review: review, event: event, body: body)
        } else {
          .submitNew(pullRequest: pullRequest, commit: reviewedCommit, event: event, body: body)
        }
      return finish(send(mutation).map { _ in nil }, else: pendingReview)
    case .updateComment(let comment, let body):
      return finish(
        send(.updateComment(comment, body: body)).map { _ in pendingReview }, else: pendingReview)
    case .deleteComment(let comment):
      return finish(
        send(.deleteComment(comment)).map { _ in pendingReview }, else: pendingReview)
    }
  }

  /// 通れば、その後の未送信のレビュー。通らなければ `fallback`（送る前に分かっていたもの）。
  private func finish(
    _ sent: Result<String?, GitHubFailure>, else fallback: String?
  ) -> GitHubReviewWriteResult {
    switch sent {
    case .success(let review): GitHubReviewWriteResult(pendingReview: review, failure: nil)
    case .failure(let failure): GitHubReviewWriteResult(pendingReview: fallback, failure: failure)
    }
  }

  /// mutation を 1 回送り、レスポンスに載った ID を返す。クエリと変数は 1 つの JSON にまとめて標準入力で渡す——本文を argv に
  /// 載せない（プロセスの一覧から見えない）。値の型は JSON が持つので、値ごとに `-f`（文字列のまま）と `-F`（`@` で始まる値を
  /// ファイルとして読み、`true`・`null`・数字を読み替える）を選び分けずに済む。
  private func send(_ mutation: GitHubReviewMutation) -> Result<String, GitHubFailure> {
    guard let input = try? mutation.requestBody() else { return .failure(.reason("")) }
    let out = cli.runSync(
      gh, GitHubReviewMutation.arguments, cwd: NSHomeDirectory(), call: .write, stdin: input)
    if let failure = out.failure { return .failure(failure) }
    guard let id = GitHubReviewMutation.writtenID(from: out.stdout) else {
      return .failure(.reason(""))
    }
    return .success(id)
  }
}

private enum ReviewReading {
  case read(GitHubPullRequestReview)
  case failed(GitHubFailure)
  /// 読んでいる間に、PR の先頭のコミットが動いた。
  case moved
}

/// レビューのやりとりを最初のページから読む 1 回分の処理。
private struct ReviewRead {
  let cli: GitHubCLI
  let gh: String
  let id: GitHubItemID

  func read() -> ReviewReading {
    let first: Result<GitHubReviewQuery.FirstPage, GitHubFailure> = cli.decodeSync(
      gh, GitHubReviewQuery.firstPageArguments(id), cwd: NSHomeDirectory())
    var review: GitHubPullRequestReview
    var pageInfo: GitHubPage<GitHubPullRequestReview.Thread>.PageInfo
    switch first {
    case .failure(let failure): return .failed(failure)
    case .success(let page): (review, pageInfo) = (page.review, page.threads)
    }
    while pageInfo.hasNextPage, let cursor = pageInfo.endCursor {
      let next: Result<GitHubReviewQuery.NextPage, GitHubFailure> = cli.decodeSync(
        gh, GitHubReviewQuery.nextPageArguments(id, after: cursor), cwd: NSHomeDirectory())
      switch next {
      case .failure(let failure): return .failed(failure)
      case .success(let page):
        guard page.headCommit == review.headCommit else { return .moved }
        review.threads += page.threads.nodes
        pageInfo = page.threads.pageInfo
      }
    }
    return .read(review)
  }
}
