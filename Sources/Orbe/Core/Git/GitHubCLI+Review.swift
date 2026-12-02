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

  /// スレッドへの返信 1 つを、PR `nodeID` に送る。引数の意味は `writeReview` と同じ。
  func reply(
    _ reply: GitHubReply, pullRequest nodeID: String, pendingReview: String?,
    reviewedCommit: String, completion: @escaping (GitHubReplyResult) -> Void
  ) {
    queue.async {
      let result =
        self.resolveGh().map { gh in
          GitHubReviewWriting(
            cli: self, gh: gh, pullRequest: nodeID, pendingReview: pendingReview,
            reviewedCommit: reviewedCommit
          ).reply(reply)
        } ?? GitHubReplyResult(pendingReview: pendingReview, outcome: .failed(.reason("")))
      DispatchQueue.main.async { completion(result) }
    }
  }
}

/// レビューへの書き込み（返信を除く）。新しいスレッドは、未送信のレビューに積む。ほかは、その場で反映される。
enum GitHubReviewWrite: Equatable {
  /// 行の範囲 `lines` に新しいスレッドを付ける。`commit` は、行の番号を数えた diff の PR の先頭のコミット。未送信のレビューが
  /// 無ければ、作るレビューをこのコミットに結ぶ。在れば使わない（足すスレッドの入力にコミットの欄が無く、行は GitHub が
  /// 決めるコミットの diff の行として読まれる）。
  case addThread(path: String, lines: GitHubLineRange, commit: String, body: String)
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
}

/// 返信の届け方。
enum GitHubReplyDelivery: Equatable {
  /// 自分の未送信のレビューに積む（無ければ作ってから積む）。レビューを送信するまで、ほかの人に見えない。
  case toPendingReview
  /// 未送信のレビューを経ずに、すぐ公開する。自分の未送信のレビューが在れば、GitHub は受け付けない。
  case published
}

/// スレッド `thread` への返信。`resolve` なら、返信が通った後にスレッドを解決する。
struct GitHubReply: Equatable {
  let thread: String
  let body: String
  let delivery: GitHubReplyDelivery
  let resolve: Bool
}

/// 返信の結果。
struct GitHubReplyResult: Equatable {
  enum Outcome: Equatable {
    case passed
    /// 返信が通らなかった。時間切れなど、要求を送った後の失敗では、GitHub に届いている場合がある。
    case failed(GitHubFailure)
    /// 返信は通り、続く解決だけが通らなかった。
    case repliedOnly(GitHubFailure)
    /// 自分の未送信のレビューが在るために、すぐ公開する返信を公開できなかった。何も書かれていない。
    case pendingReviewExists
  }

  /// 書き込みの後の自分の未送信のレビュー（分かった限り）。
  let pendingReview: String?
  let outcome: Outcome
}

/// 書き込み 1 つを、GitHub への呼び出しに分けて順に送る。未送信のレビューがあればその ID を名指しする。無いときの
/// スレッドの追加は、レビューの作成と最初のスレッドを 1 回の呼び出しで送る（スレッドが通らなければ、空の未送信のレビューを
/// GitHub に残さない）。無いときのレビューに積む返信は、レビューを作ってから返信する（→ `addToPendingReview`）。すぐ公開する
/// 返信は REST で書く（→ `publish`）。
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

  func reply(_ reply: GitHubReply) -> GitHubReplyResult {
    switch reply.delivery {
    case .toPendingReview: addToPendingReview(reply)
    case .published: publish(reply)
    }
  }

  /// レビューに積む返信。この返信のために作ったレビューは、返信が届いていないと分かったら消す——空の未送信のレビューが
  /// 残ると、GitHub はすぐ公開する返信を受けない。届いたかが分からなければ（→ `SendFailure`）、消すと積んだ返信ごと消える
  /// ので消さない。消せなくても、返信の結果は変えない。
  private func addToPendingReview(_ reply: GitHubReply) -> GitHubReplyResult {
    let review: String
    let created: Bool
    if let pendingReview {
      (review, created) = (pendingReview, false)
    } else {
      switch send(.createReview(pullRequest: pullRequest, commit: reviewedCommit, thread: nil)) {
      case .failure(let failure):
        return GitHubReplyResult(pendingReview: nil, outcome: .failed(failure))
      case .success(let id): (review, created) = (id, true)
      }
    }
    if case .failure(let unsent) = attempt(
      .reply(thread: reply.thread, review: review, body: reply.body))
    {
      let discards = created && !unsent.mayHaveLanded
      return GitHubReplyResult(
        pendingReview: discards ? discard(review) : review, outcome: .failed(unsent.failure))
    }
    return GitHubReplyResult(pendingReview: review, outcome: resolve(after: reply))
  }

  /// 未送信のレビュー `review` を消し、その後の未送信のレビュー（消せたら nil、消せなければ `review`）を返す。
  private func discard(_ review: String) -> String? {
    if case .success = send(.deleteReview(review)) { return nil }
    return review
  }

  /// すぐ公開する返信。REST の返信は、未送信のレビューが在れば拒否して何も書かない（GraphQL の返信は、レビューを名指し
  /// しなくても、在る未送信のレビューへ黙って積む）。REST はスレッドではなく最初のコメントを数値の ID で名指しするので、
  /// 書く直前に宛先と未送信のレビューを問い合わせる。結果に載せる書き込みの後の未送信のレビューは、問い合わせの
  /// 答え（問い合わせが通らなければ、送る前に分かっていたもの）。
  private func publish(_ reply: GitHubReply) -> GitHubReplyResult {
    let target: GitHubReviewQuery.ReplyTarget
    switch cli.decodeSync(
      gh, GitHubReviewQuery.replyTargetArguments(thread: reply.thread), cwd: NSHomeDirectory()
    ) as Result<GitHubReviewQuery.ReplyTarget, GitHubFailure> {
    case .failure(let failure):
      return GitHubReplyResult(pendingReview: pendingReview, outcome: .failed(failure))
    case .success(let found): target = found
    }
    if let review = target.pendingReview {
      return GitHubReplyResult(pendingReview: review, outcome: .pendingReviewExists)
    }
    guard let input = try? JSONEncoder().encode(["body": reply.body]) else {
      return GitHubReplyResult(pendingReview: nil, outcome: .failed(.reason("")))
    }
    let out = cli.runSync(
      gh, GitHubReplyREST.arguments(target), cwd: NSHomeDirectory(), call: .write, stdin: input)
    if let failure = out.failure {
      return GitHubReplyResult(
        pendingReview: nil,
        outcome: GitHubReplyREST.rejectsForPendingReview(out.stdout)
          ? .pendingReviewExists : .failed(failure))
    }
    guard GitHubReplyREST.isWritten(out.stdout) else {
      return GitHubReplyResult(pendingReview: nil, outcome: .failed(.reason("")))
    }
    return GitHubReplyResult(pendingReview: nil, outcome: resolve(after: reply))
  }

  /// 返信が通った後の解決（頼まれていれば）。
  private func resolve(after reply: GitHubReply) -> GitHubReplyResult.Outcome {
    guard reply.resolve else { return .passed }
    if case .failure(let failure) = send(.setResolved(thread: reply.thread, true)) {
      return .repliedOnly(failure)
    }
    return .passed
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
    attempt(mutation).mapError(\.failure)
  }

  /// `send` と同じく送り、通らなければ、GitHub に届いたかが分かるかどうかも返す。
  private func attempt(_ mutation: GitHubReviewMutation) -> Result<String, SendFailure> {
    guard let input = try? mutation.requestBody() else {
      return .failure(SendFailure(failure: .reason(""), mayHaveLanded: false))
    }
    let out = cli.runSync(
      gh, GitHubReviewMutation.arguments, cwd: NSHomeDirectory(), call: .write, stdin: input)
    if let failure = out.failure {
      return .failure(SendFailure(failure: failure, mayHaveLanded: !out.provesUnapplied))
    }
    guard let id = GitHubReviewMutation.writtenID(from: out.stdout) else {
      return .failure(SendFailure(failure: .reason(""), mayHaveLanded: true))
    }
    return .success(id)
  }
}

/// 通らなかった mutation 1 回。`mayHaveLanded` は、GitHub が書き込みを受けていないと確実には言えないとき真になる。偽になる
/// のは、要求が GitHub に出ていない（要求を組めない・gh を起動できない・接続を張る前の失敗）か、GitHub がエラーとして答えた
/// とき（→ `GitHubCLI.Output.provesUnapplied`）だけ。時間切れ・送った後でも出うる失敗（接続の切断・HTTP 5xx など）・gh が
/// 終了コード 0 で終わったのに答えを読めないとき（受けた後で、答えの読み取りだけが失敗した場合がある）は真。
private struct SendFailure: Error {
  let failure: GitHubFailure
  let mayHaveLanded: Bool
}

/// すぐ公開する返信の REST の呼び出し（`POST repos/{owner}/{repo}/pulls/{番号}/comments/{最初のコメント}/replies`）。本文は
/// 標準入力の JSON で渡す。
enum GitHubReplyREST {
  static func arguments(_ target: GitHubReviewQuery.ReplyTarget) -> [String] {
    [
      "api", "--hostname", "github.com", "-X", "POST",
      "repos/\(target.repository)/pulls/\(target.number)/comments/\(target.comment)/replies",
      "--input", "-",
    ]
  }

  /// 作ったコメントの ID が載っていれば、返信は通った。
  static func isWritten(_ stdout: Data) -> Bool {
    (try? JSONDecoder().decode(Written.self, from: stdout)) != nil
  }

  /// 終了コードが 0 以外だった返信の応答（gh は HTTP のエラーの本文を標準出力に出す）が、自分の未送信のレビューが在ることを理由に
  /// した拒否か。GitHub はこれを HTTP 422 で、`errors` に `resource` が `PullRequestReview`・`field` が `user_id` の
  /// 項目を載せて返す（文面は `user_id can only have one pending review per pull request`。文面では見分けない）。
  static func rejectsForPendingReview(_ stdout: Data) -> Bool {
    (try? JSONDecoder().decode(Rejection.self, from: stdout))?.errors?.contains {
      $0.resource == "PullRequestReview" && $0.field == "user_id"
    } ?? false
  }

  private struct Written: Decodable { let id: Int }

  private struct Rejection: Decodable { let errors: [RejectionReason]? }
}

/// REST の応答の `errors` の 1 項目。
private struct RejectionReason: Decodable {
  let resource: String?
  let field: String?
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
