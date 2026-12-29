import Foundation

extension PullRequestState {
  enum Placement: Equatable {
    case placeable
    case unplaceable
    case unknown
  }

  enum PlacementEnds: Equatable {
    case unknown
    case failed
    case ready(DiffEnds, isCurrent: Bool)
  }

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

  func placement(of thread: GitHubPullRequestReview.Thread, shown ends: DiffEnds) -> Placement {
    let isCurrent = diffEnds == ends
    return Self.placement(
      of: thread,
      in: PlacementInputs(
        review: review, head: ends.head, ends: .ready(ends, isCurrent: isCurrent),
        files: isCurrent ? changedFiles : nil, readsStopped: stoppedAligning))
  }

  func currentPlacement(of thread: GitHubPullRequestReview.Thread) -> Placement {
    Self.placement(of: thread, in: placementInputs)
  }

  var boundsFailedForCurrentContent: Bool {
    guard case .failed(let at, _) = bounds else { return false }
    return at == content.map { Ends(base: $0.baseCommit, head: $0.headCommit) }
  }

  struct PendingComment: Equatable {
    let id: String
    let thread: String
    let path: String
    let lines: GitHubLineRange?
    let body: String
    let isPlaceable: Bool
  }

  struct UnresolvedThread: Equatable {
    let thread: String
    let comment: String
    let path: String
    let lines: GitHubLineRange?
    let author: String?
    let firstLine: String
    let createdAt: Date
    let isPlaceable: Bool
  }

  struct PlacementInputs {
    let review: GitHubPullRequestReview?
    let head: String?
    let ends: PlacementEnds
    let files: PrChangedFiles?
    let readsStopped: Bool
  }

  struct PlacementAnswer {
    let placement: Placement
    let ends: DiffEnds
  }

  nonisolated static func kept(
    _ answer: PlacementAnswer?, for thread: GitHubPullRequestReview.Thread, at ends: DiffEnds,
    isCurrent: Bool
  ) -> Placement? {
    guard let answer, answer.ends == ends, thread.side == .new || isCurrent else { return nil }
    return answer.placement
  }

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

  struct Placements {
    let pendingComments: [PendingComment]
    let unresolvedThreads: [UnresolvedThread]
    let resolvedThreadCount: Int
    let unresolvedCounts: [String: Int]
    let outdatedThreadCount: Int
    let commentCounts: [String: Int]
    let answers: [String: PlacementAnswer]

    static let empty = Placements(
      pendingComments: [], unresolvedThreads: [], resolvedThreadCount: 0, unresolvedCounts: [:],
      outdatedThreadCount: 0, commentCounts: [:], answers: [:])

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

  private var placementInputs: PlacementInputs {
    let ends: PlacementEnds
    if let diffEnds {
      ends = .ready(diffEnds, isCurrent: true)
    } else if boundsFailedForCurrentContent {
      ends = .failed
    } else {
      ends = .unknown
    }
    return PlacementInputs(
      review: review, head: content?.headCommit, ends: ends, files: changedFiles,
      readsStopped: stoppedAligning)
  }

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

  var placements: Placements {
    assert(!placementsAreStale, "置き方の材料が変わったのに作り直していない（材料の didSet を確かめる）")
    return placementsMade
  }

  var pendingComments: [PendingComment] { placements.pendingComments }
  var outdatedThreadCount: Int { placements.outdatedThreadCount }
}
