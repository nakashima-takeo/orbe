import Foundation

/// スレッドの置き方——スレッドを diff に置けるかの決まり（1 つ）と、それから導く未送信のコメントの一覧・未解決のスレッドの
/// 一覧と解決済みの数・今の diff に置けない未解決のスレッドの数・ファイルごとのコメント数。コメントの層・ポップアップ・PR の
/// 一覧・概要のどれもが、この決まりを読む。
extension PullRequestState {
  /// スレッドを diff に置けるか。「まだ分からない」は、読みが走っている間（両端を求めている・版を揃える読みを待っている）
  /// だけで、これ以上読まない間は置けないと答える。
  ///
  /// 「まだ分からない」の間は、前に決まった答えを保つ（コメントの層は前に置いた絵を残し、導いた値は前の答えを使う →
  /// `Placements`）。前に決まった答えが無ければ、読む側ごとに次のように扱う（ここだけに書く）:
  /// - コメントの層: 置かない（決まるまで待つ。返信の書きかけがあれば行を追う欄に残す）。
  /// - ポップアップの未送信のコメントの一覧・概要の未解決のスレッドの一覧: 置けるとみなす（押せば概要の一覧へ移り、置かれたら
  ///   見せる）。
  /// - ファイルごとの未解決のスレッドの数: 数えない。
  /// - 今の diff に置けない未解決のスレッドの数: 数えない。
  /// - PR の一覧のファイルの行のコメント数: 数えない。
  enum Placement: Equatable {
    case placeable
    case unplaceable
    case unknown
  }

  /// 置き方を決める diff の両端の様子。
  enum PlacementEnds: Equatable {
    /// 求めている最中（まだ求めていない・中身の先頭が変わって求め直す前を含む）。
    case unknown
    /// 求められない（diff を表示できない）。
    case failed
    /// 求め終えた両端。`isCurrent` は、それが今の PR の両端か（diff が新しい両端の本文を読み終えるまでは、前の両端を見せる）。
    case ready(DiffEnds, isCurrent: Bool)
  }

  /// 置き方の決まり。スレッド `thread` を、材料 `inputs`（スレッドを読んだレビューのやりとり・diff の版の先頭・両端の様子・
  /// GitHub が答えた変更ファイル・揃える読みをやめているか）の diff に置けるか。
  /// - 行を持たない（ファイル単位）・diff を表示できない → 置けない。
  /// - スレッドを読んだ版と diff の版が違う・分からない → 揃える読みをやめていなければまだ分からない（揃う読みを待つ）。揃える
  ///   読みをやめていれば（次に人が再読込するまで読まない）置けない（待っても揃わない）。
  /// - 変更ファイルが対象の両端と版一致しており、変更ファイルに含まれないパス → 置けない。
  /// - 新しい側の行 → 置ける。
  /// - 古い側の行 → 今の PR の両端を求め終えていれば、rename の判定が GitHub と手元で同じなら置け、違えば置けない（古い側の
  ///   行の対応が変わる）。求めている最中・diff が前の両端を見せている間は、まだ分からない。
  nonisolated static func placement(
    of thread: GitHubPullRequestReview.Thread, in inputs: PlacementInputs
  ) -> Placement {
    guard thread.lines != nil, inputs.ends != .failed else { return .unplaceable }
    guard let head = inputs.head, inputs.review?.headCommit == head else {
      return inputs.readsStopped ? .unplaceable : .unknown
    }
    if let files = inputs.files, !files.contains(thread.path) { return .unplaceable }
    guard thread.side == .old else { return .placeable }
    guard case .ready(let ends, isCurrent: true) = inputs.ends, let files = inputs.files else {
      return .unknown
    }
    return agreesOnRename(of: thread.path, files, ends) ? .placeable : .unplaceable
  }

  /// diff が両端 `ends` を見せているときの、スレッド `thread` の置き方（コメントの層が読む）。
  /// 変更ファイルの含有判定は、表示中の両端 `ends` が今の PR の両端と一致しているときだけ適用する。
  func placement(of thread: GitHubPullRequestReview.Thread, shown ends: DiffEnds) -> Placement {
    let isCurrent = diffEnds == ends
    return Self.placement(
      of: thread,
      in: PlacementInputs(
        review: review, head: ends.head, ends: .ready(ends, isCurrent: isCurrent),
        files: isCurrent ? changedFiles : nil, readsStopped: stoppedAligning))
  }

  /// 今の PR の材料におけるスレッド `thread` の置き方。
  func currentPlacement(of thread: GitHubPullRequestReview.Thread) -> Placement {
    Self.placement(of: thread, in: placementInputs)
  }

  /// 今の PR の中身の両端に対する diff の両端解決が失敗している。
  var boundsFailedForCurrentContent: Bool {
    guard case .failed(let at, _) = bounds else { return false }
    return at == content.map { Ends(base: $0.baseCommit, head: $0.headCommit) }
  }

  // MARK: - 導いた値

  /// 未送信のコメント 1 件。
  struct PendingComment: Equatable {
    /// コメントの id。
    let id: String
    let thread: String
    let path: String
    /// スレッドが付いた行の範囲。行を持たないスレッドなら nil。
    let lines: GitHubLineRange?
    let body: String
    /// 今の diff に置ける（置き方が「まだ分からない」間は、置けるとみなす）。
    let isPlaceable: Bool
  }

  /// 未解決のスレッド 1 つ——スレッドの場所と、最初のコメントの書いた人・本文の先頭の 1 行・時刻。
  struct UnresolvedThread: Equatable {
    let thread: String
    /// 最初のコメントの id。
    let comment: String
    let path: String
    /// スレッドが付いた行の範囲。行を持たないスレッドなら nil。
    let lines: GitHubLineRange?
    let author: String?
    let firstLine: String
    let createdAt: Date
    /// 今の diff に置ける（置き方が「まだ分からない」間は、置けるとみなす）。
    let isPlaceable: Bool
  }

  /// 置き方の材料——最後に読めたレビューのやりとり・中身の先頭・diff の両端の様子・対象の両端と版一致した変更ファイル
  /// （版不一致なら nil）・揃える読みをやめているか。
  struct PlacementInputs {
    let review: GitHubPullRequestReview?
    let head: String?
    let ends: PlacementEnds
    let files: PrChangedFiles?
    let readsStopped: Bool
  }

  /// 保つ置き方の答え——置けるか、と、それを決めた今の PR の diff の両端。
  struct PlacementAnswer {
    let placement: Placement
    let ends: DiffEnds
  }

  /// 前に決まった答えを、両端 `ends` の diff（`isCurrent` は、それが今の PR の両端か）のスレッド `thread` に使えるか——使える
  /// なら、その答え。使えるのは、答えを決めたときの両端が `ends` と同じ間だけ（先頭が替われば行も変わりうる）で、古い側の行は、
  /// さらに `ends` が今の PR の両端のときだけ（両端が替わる間は、古い側の行のスレッドを前の並びに置かない）。前の答えを保つか
  /// どうかを決めるのは、ここ 1 か所——導いた値（今の両端について）も、コメントの層（diff が見せている両端について）も、これを
  /// 読む。
  nonisolated static func kept(
    _ answer: PlacementAnswer?, for thread: GitHubPullRequestReview.Thread, at ends: DiffEnds,
    isCurrent: Bool
  ) -> Placement? {
    guard let answer, answer.ends == ends, thread.side == .new || isCurrent else { return nil }
    return answer.placement
  }

  /// diff が両端 `ends` を見せているとき、スレッド `thread` の絵を、前に置いた行に残すか（コメントの層が、スレッドを読んだ版と
  /// diff の版が違う間に読む）。置き方が決まっていればそれに従い、まだ分からなければ、前に決まった答えを使えるときだけ残す。
  func keepsPlacement(of thread: GitHubPullRequestReview.Thread, shown ends: DiffEnds) -> Bool {
    switch placement(of: thread, shown: ends) {
    case .placeable: true
    case .unplaceable: false
    case .unknown:
      Self.kept(
        placementsMade.answers[thread.id], for: thread, at: ends, isCurrent: diffEnds == ends)
        == .placeable
    }
  }

  /// 置き方から導いた値。材料（`PlacementInputs`）と、前に作った値だけから作る。読みが走っている間（まだ分からない）は、
  /// スレッドごとに前に決まった答えを使える間（→ `kept`）はそれを使う——コメントの層が前に置いた絵を残すのと同じ決まりで、
  /// 読み直しの途中で一覧・数が揺れない。使えなければ、まだ分からないまま（一覧は置けるとみなし、数は数えない）。前に
  /// 決まった答え（`answers`）は、今の PR の両端を求め終えていたときに決まったものだけを持ち、まだ分からない間は持ち越す
  /// （コメントの層は、diff が見せている両端について読む）。
  struct Placements {
    /// 最後に読めたレビューのやりとりの、未送信のコメント。並びはパスの順 → 終わりの行の順（行を持たないものはそのファイルの最後）→
    /// 書いた時刻の順。
    let pendingComments: [PendingComment]
    /// 最後に読めたレビューのやりとりの、未解決のスレッド（並びは未送信のコメントと同じ）と、解決済みのスレッドの数。
    let unresolvedThreads: [UnresolvedThread]
    let resolvedThreadCount: Int
    /// ファイルごとの、今の diff に置ける未解決のスレッドの数。
    let unresolvedCounts: [String: Int]
    /// 今の diff に置けない未解決のスレッドの数。
    let outdatedThreadCount: Int
    /// ファイルごとの、今の diff に置けるスレッドのコメントの総数。
    let commentCounts: [String: Int]
    /// スレッドごとの、前に決まった答えと、それを決めた diff の両端（スレッドの id ごと）。
    let answers: [String: PlacementAnswer]

    static let empty = Placements(
      pendingComments: [], unresolvedThreads: [], resolvedThreadCount: 0, unresolvedCounts: [:],
      outdatedThreadCount: 0, commentCounts: [:], answers: [:])

    /// 一覧の並び——パスの順 → 終わりの行の順（行を持たないものはそのファイルの最後）→ 書いた時刻の順。
    private static func precedes(
      _ a: (thread: GitHubPullRequestReview.Thread, comment: GitHubPullRequestReview.Comment),
      _ b: (thread: GitHubPullRequestReview.Thread, comment: GitHubPullRequestReview.Comment)
    ) -> Bool {
      if a.thread.path != b.thread.path { return a.thread.path < b.thread.path }
      let (x, y) = (a.thread.lines?.end.line, b.thread.lines?.end.line)
      if x != y { return (x ?? .max) < (y ?? .max) }
      return (a.comment.createdAt, a.comment.id) < (b.comment.createdAt, b.comment.id)
    }

    init(_ inputs: PlacementInputs, previous: Placements) {
      let threads = inputs.review?.threads ?? []
      var current: DiffEnds?
      if case .ready(let ends, isCurrent: true) = inputs.ends { current = ends }
      var answers: [String: PlacementAnswer] = [:]
      var placements: [String: Placement] = [:]
      for thread in threads {
        let answer = PullRequestState.placement(of: thread, in: inputs)
        if answer != .unknown {
          placements[thread.id] = answer
          if let current {
            answers[thread.id] = PlacementAnswer(placement: answer, ends: current)
          }
        } else {
          answers[thread.id] = previous.answers[thread.id]
          if let current {
            placements[thread.id] = PullRequestState.kept(
              previous.answers[thread.id], for: thread, at: current, isCurrent: true)
          }
        }
      }
      let placement = { (thread: GitHubPullRequestReview.Thread) in
        placements[thread.id] ?? .unknown
      }
      let found = threads.flatMap { thread in
        thread.comments.filter(\.isPending).map { (thread: thread, comment: $0) }
      }
      pendingComments = found.sorted(by: Self.precedes).map { thread, comment in
        PendingComment(
          id: comment.id, thread: thread.id, path: thread.path, lines: thread.lines,
          body: comment.body, isPlaceable: placement(thread) != .unplaceable)
      }
      unresolvedThreads = threads.compactMap { thread in
        guard !thread.isResolved, let first = thread.comments.first else { return nil }
        return (thread: thread, comment: first)
      }.sorted(by: Self.precedes).map { thread, comment in
        UnresolvedThread(
          thread: thread.id, comment: comment.id, path: thread.path, lines: thread.lines,
          author: comment.author,
          firstLine: PrCommentPicture.firstLine(comment.body),
          createdAt: comment.createdAt, isPlaceable: placement(thread) != .unplaceable)
      }
      resolvedThreadCount = threads.count(where: \.isResolved)
      var unresolved: [String: Int] = [:]
      for thread in threads where !thread.isResolved && placement(thread) == .placeable {
        unresolved[thread.path, default: 0] += 1
      }
      unresolvedCounts = unresolved
      outdatedThreadCount = threads.count { !$0.isResolved && placement($0) == .unplaceable }
      var counts: [String: Int] = [:]
      for thread in threads where placement(thread) == .placeable {
        counts[thread.path, default: 0] += thread.comments.count
      }
      commentCounts = counts
      self.answers = answers
    }

    private init(
      pendingComments: [PendingComment], unresolvedThreads: [UnresolvedThread],
      resolvedThreadCount: Int, unresolvedCounts: [String: Int], outdatedThreadCount: Int,
      commentCounts: [String: Int], answers: [String: PlacementAnswer]
    ) {
      self.pendingComments = pendingComments
      self.unresolvedThreads = unresolvedThreads
      self.resolvedThreadCount = resolvedThreadCount
      self.unresolvedCounts = unresolvedCounts
      self.outdatedThreadCount = outdatedThreadCount
      self.commentCounts = commentCounts
      self.answers = answers
    }
  }

  /// 置き方の材料。作り直すのは、ここで読む値（レビューのやりとり・中身と変更ファイル・diff の両端・揃える読みの様子）が
  /// 変わった直後だけで、それぞれの `didSet` が `refreshPlacements` を呼ぶ（変更ファイルは中身の `didSet` が作る）。ここで
  /// 読む値を足したら、その値の `didSet` にも足す——足し忘れは、デバッグのビルドで導いた値を読むときに止まる
  /// （→ `placements`）。
  private var placementInputs: PlacementInputs {
    let ends: PlacementEnds
    if let diffEnds {
      ends = .ready(diffEnds, isCurrent: true)
    } else if case .failed(let at, _) = bounds,
      at == content.map({ Ends(base: $0.baseCommit, head: $0.headCommit) })
    {
      ends = .failed
    } else {
      ends = .unknown
    }
    return PlacementInputs(
      review: review, head: content?.headCommit, ends: ends, files: changedFiles,
      readsStopped: stoppedAligning)
  }

  /// 置き方から導いた値を、今の材料で作り直す。デバッグのビルドでは、材料を読んだ値の変化を見張り、作り直す前に変わったら
  /// 印を付ける。
  func refreshPlacements() {
    #if DEBUG
      let inputs = withObservationTracking {
        placementInputs
      } onChange: { [weak self] in
        MainActor.assumeIsolated { self?.placementsAreStale = true }
      }
      placementsAreStale = false
    #else
      let inputs = placementInputs
    #endif
    placementsMade = Placements(inputs, previous: placementsMade)
  }

  /// 置き方から導いた値。
  var placements: Placements {
    assert(!placementsAreStale, "置き方の材料が変わったのに作り直していない（材料の didSet を確かめる）")
    return placementsMade
  }

  var pendingComments: [PendingComment] { placements.pendingComments }
  var outdatedThreadCount: Int { placements.outdatedThreadCount }
}
