#if DEBUG
  import Foundation

  final class PrFixtureReview {
    enum Writes {
      case succeed
      case hold
      case fail(GitHubFailure)
    }

    var writes = Writes.succeed
    var resolveFailure: GitHubFailure?
    var viewerIsAuthor = false
    var readFailure: GitHubFailure?
    private let head: () -> String
    private var threads: [GitHubPullRequestReview.Thread]
    private var pendingID: String? = "PRR_1"
    private var held: [() -> Void] = []
    private var serial = 0

    static let path = "src/agent/StateHooks.swift"

    init(head: @escaping () -> String) {
      self.head = head
      threads = Self.initialThreads(now: Date())
    }

    private static let legacyBody = """
      **旧い経路**では `append` の後に `notify` を *毎回* 呼んでいた。

      - 呼ぶ回数: ~~イベントごと~~ → まとめて 1 回
      - 経緯は [設計メモ](https://example.com/hooks) に

      ```swift
      buffer.append(event)
      renderer.notify(.hooksDidEmit)
      ```

      > 描画は最新の状態だけを見せればよい
      """

    private static func initialThreads(now: Date) -> [GitHubPullRequestReview.Thread] {
      let ago = { (minutes: Double) in now.addingTimeInterval(-minutes * 60) }
      return [
        Self.thread(
          "T_coalesce", lines: Self.at(12),
          [
            .init(
              id: "C_1", url: Self.url("C_1"), author: "you",
              body: "tail だけ見ると、間に別種のイベントが挟まったときに畳み損ねない？ `merges(event)` の前に種別チェックが要る気がする。",
              createdAt: ago(5), isPending: true, canEdit: true, canDelete: true),
            .init(
              id: "C_2", url: Self.url("C_2"), author: "claude",
              body:
                "意図的に tail のみです。tail 以外を畳むとキュー順序が崩れます。挟まった場合は畳まず append する分岐を `merges` 側に足し、テストを追加しました。",
              createdAt: ago(3), isPending: false),
          ]),
        Self.thread(
          "T_branch",
          lines: GitHubLineRange(
            start: GitHubLine(side: .new, line: 14), end: GitHubLine(side: .new, line: 16)),
          [
            .init(
              id: "C_7", url: Self.url("C_7"), author: "octocat",
              body: "else の側も tail を更新しなくてよいですか？",
              createdAt: ago(20), isPending: false)
          ]),
        Self.thread(
          "T_legacy", lines: Self.at(10, side: .old),
          [
            .init(
              id: "C_3", url: Self.url("C_3"), author: "octocat",
              body: legacyBody,
              createdAt: ago(180), isPending: false)
          ]),
        Self.thread(
          "T_count", lines: Self.at(22), resolved: true,
          [
            .init(
              id: "C_4", url: Self.url("C_4"), author: "claude", body: "数は描画の負荷の目安として残します。",
              createdAt: ago(60 * 26), isPending: false)
          ]),
        Self.thread(
          "T_outdated", lines: nil,
          [
            .init(
              id: "C_5", url: Self.url("C_5"), author: "octocat", body: "前の版の行のコメント",
              createdAt: ago(60 * 50), isPending: false)
          ]),
        Self.thread(
          "T_readme", path: "README.md", lines: Self.at(3),
          [
            .init(
              id: "C_6", url: Self.url("C_6"), author: "octocat", body: "「畳んでから」の意味を補ってください。",
              createdAt: ago(90), isPending: false)
          ]),
      ]
    }

    private static func ownThreads(now: Date) -> [GitHubPullRequestReview.Thread] {
      let ago = { (minutes: Double) in now.addingTimeInterval(-minutes * 60) }
      let own = { (id: String, body: String, minutes: Double, pending: Bool) in
        GitHubPullRequestReview.Comment(
          id: id, url: Self.url(id), author: "you", body: body, createdAt: ago(minutes),
          isPending: pending, canEdit: true, canDelete: true)
      }
      return [
        Self.thread(
          "T_own_line", lines: Self.at(10), [own("C_10", "queue の優先度は指定しなくてよい？", 8, true)]),
        Self.thread(
          "T_own_range",
          lines: GitHubLineRange(
            start: GitHubLine(side: .new, line: 12), end: GitHubLine(side: .new, line: 13)),
          [own("C_11", "同じ種別のイベントだけを畳む条件は、tail を置き換える前のここで確かめておきたいです。", 6, true)]),
        Self.thread(
          "T_suggest", lines: Self.at(15),
          [
            .init(
              id: "C_12", url: Self.url("C_12"), author: "octocat",
              body: "append の前に、上限を渡しておきませんか。\n\n```suggestion\n"
                + "        self.buffer.append(event, limit: 64)\n```",
              createdAt: ago(40), isPending: false)
          ]),
        Self.thread(
          "T_suggest_range",
          lines: GitHubLineRange(
            start: GitHubLine(side: .new, line: 16), end: GitHubLine(side: .new, line: 17)),
          [
            own(
              "C_13",
              "通知は main でまとめて出す形にしたいです。\n\n```suggestion\n      }\n"
                + "      DispatchQueue.main.async {\n        self.renderer.notify(.hooksDidEmit)\n"
                + "      }\n```", 30, false),
            .init(
              id: "C_14", url: Self.url("C_14"), author: "claude", body: "main へ寄せる形に直します。",
              createdAt: ago(25), isPending: false),
          ]),
      ]
    }

    private static func overviewThreads(now: Date) -> [GitHubPullRequestReview.Thread] {
      let ago = { (minutes: Double) in now.addingTimeInterval(-minutes * 60) }
      let one = { (id: String, author: String, body: String, minutes: Double) in
        GitHubPullRequestReview.Comment(
          id: id, url: Self.url(id), author: author, body: body, createdAt: ago(minutes),
          isPending: false)
      }
      return [
        Self.thread(
          "T_sora", lines: Self.at(12),
          [one("C_20", "sora", "別の種類の知らせが間に挟まったときの順序を、テストで固定したいです。", 12)]),
        Self.thread(
          "T_ren", path: "README.md", lines: Self.at(3),
          [one("C_21", "ren", "「畳んでから」の意味を、1 文で補ったほうが読みやすいと思います。", 60)]),
        Self.thread(
          "T_done_1", lines: Self.at(22), resolved: true,
          [one("C_22", "claude", "数は描画の負荷の目安として残します。", 60 * 26)]),
        Self.thread(
          "T_done_2", lines: Self.at(14), resolved: true,
          [one("C_23", "octocat", "else の側も tail を更新します。", 60 * 25)]),
        Self.thread(
          "T_done_3", path: "src/agent/HookRegistry.swift", lines: Self.at(2), resolved: true,
          [one("C_24", "ren", "hooks の並びは登録した順で足ります。", 60 * 24)]),
        Self.thread(
          "T_done_4", path: "docs/spec/hooks.md", lines: Self.at(3), resolved: true,
          [one("C_25", "sora", "仕様の文を、実装の名前に合わせました。", 60 * 23)]),
      ]
    }

    func dropPendingReview() {
      pendingID = nil
      rewriteComments { Self.comment($0, isPending: false) }
    }

    func createPendingReviewElsewhere() {
      pendingID = "PRR_elsewhere"
    }

    func showOverviewThreads() {
      threads = Self.overviewThreads(now: Date())
    }

    func resolveAll() {
      threads = threads.map {
        Self.thread($0.id, path: $0.path, lines: $0.lines, resolved: true, $0.comments)
      }
    }

    func showOwnComments() {
      threads = Self.ownThreads(now: Date())
    }

    private static func thread(
      _ id: String, path: String = path, lines: GitHubLineRange?, resolved: Bool = false,
      _ comments: [GitHubPullRequestReview.Comment]
    ) -> GitHubPullRequestReview.Thread {
      GitHubPullRequestReview.Thread(
        id: id, path: path, lines: lines, isResolved: resolved, canReply: true,
        canResolve: !resolved, canUnresolve: resolved, comments: comments)
    }

    private static func url(_ id: String) -> String {
      "https://github.com/orbe/orbe/pull/131#discussion_\(id)"
    }

    private static func at(_ line: Int, side: GitHubDiffSide = .new) -> GitHubLineRange {
      GitHubLineRange(start: nil, end: GitHubLine(side: side, line: line))
    }

    func read() -> GitHubPullRequestReview {
      GitHubPullRequestReview(
        viewerIsAuthor: viewerIsAuthor, headCommit: head(),
        pendingReview: pendingID.map {
          .init(id: $0, commentCount: threads.flatMap(\.comments).count(where: \.isPending))
        }, threads: threads)
    }

    func write(_ write: GitHubReviewWrite, completion: @escaping (GitHubReviewWriteResult) -> Void)
    {
      switch writes {
      case .succeed:
        if case .setResolved = write, let failure = resolveFailure {
          return completion(GitHubReviewWriteResult(pendingReview: pendingID, failure: failure))
        }
        apply(write)
        completion(GitHubReviewWriteResult(pendingReview: pendingID, failure: nil))
      case .hold:
        held.append { [unowned self] in self.write(write, completion: completion) }
      case .fail(let failure):
        completion(GitHubReviewWriteResult(pendingReview: pendingID, failure: failure))
      }
    }

    func reply(_ reply: GitHubReply, completion: @escaping (GitHubReplyResult) -> Void) {
      switch writes {
      case .succeed:
        completion(GitHubReplyResult(pendingReview: pendingID, outcome: apply(reply)))
      case .hold:
        held.append { [unowned self] in self.reply(reply, completion: completion) }
      case .fail(let failure):
        completion(GitHubReplyResult(pendingReview: pendingID, outcome: .failed(failure)))
      }
    }

    func release() {
      let answers = held
      held = []
      for answer in answers { answer() }
    }

    private func apply(_ write: GitHubReviewWrite) {
      serial += 1
      switch write {
      case .addThread(let path, let lines, _, let body):
        if pendingID == nil { pendingID = "PRR_\(serial)" }
        threads.append(
          Self.thread("T_written_\(serial)", path: path, lines: lines, [comment(body)]))
      case .setResolved(let id, let resolved):
        update(id) { thread in
          Self.thread(
            thread.id, path: thread.path, lines: thread.lines, resolved: resolved,
            thread.comments)
        }
      case .submit:
        pendingID = nil
        rewriteComments { Self.comment($0, isPending: false) }
      case .updateComment(let id, let body):
        rewriteComments { $0.id == id ? Self.comment($0, body: body) : $0 }
      case .deleteComment(let id):
        rewriteComments { $0.id == id ? nil : $0 }
        threads.removeAll { $0.comments.isEmpty }
        if !threads.flatMap(\.comments).contains(where: \.isPending) { pendingID = nil }
      }
    }

    private func apply(_ reply: GitHubReply) -> GitHubReplyResult.Outcome {
      serial += 1
      switch reply.delivery {
      case .toPendingReview:
        if pendingID == nil { pendingID = "PRR_\(serial)" }
      case .published:
        guard pendingID == nil else { return .pendingReviewExists }
      }
      let written = Self.comment(comment(reply.body), isPending: reply.delivery == .toPendingReview)
      let resolves = reply.resolve && resolveFailure == nil
      update(reply.thread) { thread in
        Self.thread(
          thread.id, path: thread.path, lines: thread.lines,
          resolved: thread.isResolved || resolves, thread.comments + [written])
      }
      if reply.resolve, let failure = resolveFailure { return .repliedOnly(failure) }
      return .passed
    }

    private func rewriteComments(
      _ rewrite: (GitHubPullRequestReview.Comment) -> GitHubPullRequestReview.Comment?
    ) {
      threads = threads.map { thread in
        Self.thread(
          thread.id, path: thread.path, lines: thread.lines, resolved: thread.isResolved,
          thread.comments.compactMap(rewrite))
      }
    }

    private static func comment(
      _ comment: GitHubPullRequestReview.Comment, body: String? = nil, isPending: Bool? = nil
    ) -> GitHubPullRequestReview.Comment {
      .init(
        id: comment.id, url: comment.url, author: comment.author, body: body ?? comment.body,
        createdAt: comment.createdAt, isPending: isPending ?? comment.isPending,
        canEdit: comment.canEdit, canDelete: comment.canDelete)
    }

    private func comment(_ body: String) -> GitHubPullRequestReview.Comment {
      let id = "C_written_\(serial)"
      return .init(
        id: id, url: Self.url(id), author: "you", body: body, createdAt: Date(), isPending: true,
        canEdit: true, canDelete: true)
    }

    private func update(
      _ id: String, _ body: (GitHubPullRequestReview.Thread) -> GitHubPullRequestReview.Thread
    ) {
      threads = threads.map { $0.id == id ? body($0) : $0 }
    }
  }
#endif
