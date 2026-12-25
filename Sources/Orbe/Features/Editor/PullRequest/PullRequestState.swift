import Foundation

@MainActor
protocol PullRequestStateObserver: AnyObject {
  func pullRequestStateDidChange(_ state: PullRequestState)
}

@MainActor @Observable
final class PullRequestState {
  struct Key: Hashable {
    let commonDir: String
    let id: GitHubItemID
  }

  let key: Key
  @ObservationIgnored let source: PullRequestSource
  @ObservationIgnored private(set) var repo: GitRepo?
  @ObservationIgnored private(set) var fetchRemote: String?
  @ObservationIgnored private(set) var headRemote: String?
  @ObservationIgnored var files: RootFiles?
  @ObservationIgnored lazy var tracking = TrackingRefs { [weak self] done in
    guard let self, let repo else { return done(nil) }
    done((repo, trackedRefs))
  }
  private(set) var content: GitHubPullRequestContent? {
    didSet {
      if content?.files != oldValue?.files { changedFiles = PrChangedFiles(content?.files ?? []) }
      if let head = content?.headCommit { seenHeads.insert(head) }
      refreshPlacements()
    }
  }
  private(set) var changedFiles = PrChangedFiles.empty {
    didSet { filesVersion &+= 1 }
  }
  private(set) var filesVersion = 0
  var contentFailure: GitHubFailure?
  var viewedFailure: GitHubFailure?
  private(set) var isReading = false
  private(set) var bounds = Bounds.none { didSet { refreshPlacements() } }

  var viewed: [String: Bool] = [:] {
    didSet { viewedVersion &+= 1 }
  }
  @ObservationIgnored var viewedOrder: [String: Int] = [:]
  var pendingViewed: [String: PendingViewed] = [:] {
    didSet { viewedVersion &+= 1 }
  }
  private(set) var viewedVersion = 0
  @ObservationIgnored var writes: [ViewedWrite] = []
  @ObservationIgnored var isWriting = false

  @ObservationIgnored let resultsReader: PrResultsReader
  @ObservationIgnored var seenHeads: Set<String> = []
  var review: GitHubPullRequestReview? { didSet { refreshPlacements() } }
  var placementsMade = Placements.empty
  @ObservationIgnored var placementsAreStale = false
  var reviewFailure: GitHubFailure?
  var reviewDraft = ReviewDraft()
  var submissionFailure: GitHubFailure?
  @ObservationIgnored var commentDrafts = CommentDrafts()
  var editedComments: Set<String> = []
  @ObservationIgnored var commentDraftsObservers: [WeakCommentDraftsObserver] = []
  var reviewWriteTargets: Set<ReviewTarget> = []
  @ObservationIgnored var reviewWrites: [ReviewWrite] = []
  @ObservationIgnored var isSendingReviewWrite = false
  var isReadingReview = false
  @ObservationIgnored var readReviewAgain = false
  @ObservationIgnored var reviewWrittenOrder = 0
  @ObservationIgnored var reviewReadWaiters: [() -> Void] = []
  @ObservationIgnored var pendingReviewID: String?
  @ObservationIgnored private var contentOrder = 0
  @ObservationIgnored var reviewOrder = 0
  @ObservationIgnored private var contentAnsweredOrder = 0
  @ObservationIgnored var reviewAnsweredOrder = 0
  private enum Alignment: Equatable {
    case idle
    case aligning(start: Int, seen: Set<String>)
    case stopped
  }
  private var alignment = Alignment.idle { didSet { refreshPlacements() } }
  @ObservationIgnored private var nextOrder = 0

  @ObservationIgnored private var watchers = 0
  @ObservationIgnored private var readAgain = false
  @ObservationIgnored private var observers: [WeakObserver] = []

  struct PendingViewed: Equatable {
    let value: Bool
    let order: Int
  }

  struct ViewedWrite {
    let value: Bool
    let paths: Set<String>
    let nodeID: String
    let order: Int
  }

  private struct WeakObserver {
    weak var value: PullRequestStateObserver?
  }

  private static var registry: [Key: PullRequestState] = [:]

  static func shared(for key: Key, source: PullRequestSource) -> PullRequestState {
    if let live = registry[key] { return live }
    let state = PullRequestState(key: key, source: source)
    registry[key] = state
    return state
  }

  private init(key: Key, source: PullRequestSource) {
    self.key = key
    self.source = source
    resultsReader = PrResultsReader { completion in source.results(key.id, completion) }
    resultsReader.onChange = { [weak self] in
      self?.notify()
      self?.followResultsHead()
    }
  }

  func attach(repo: GitRepo, fetchRemote: String?, headRemote: String?) {
    self.repo = repo
    self.fetchRemote = fetchRemote
    self.headRemote = headRemote
    observe()
    resolveBounds()
  }

  func addObserver(_ observer: PullRequestStateObserver) {
    observers.removeAll { $0.value == nil || $0.value === observer }
    observers.append(WeakObserver(value: observer))
  }

  func removeObserver(_ observer: PullRequestStateObserver) {
    observers.removeAll { $0.value == nil || $0.value === observer }
  }

  func notify() {
    for observer in observers { observer.value?.pullRequestStateDidChange(self) }
  }

  func beginWatching() {
    watchers += 1
    guard watchers == 1 else { return }
    resultsReader.isWatched = true
    observe()
    reload()
    resolveBounds()
  }

  func endWatching() {
    guard watchers > 0 else { return }
    watchers -= 1
    guard watchers == 0 else { return }
    resultsReader.isWatched = false
    unobserve()
  }

  var isWatched: Bool { watchers > 0 }

  var results: GitHubPullRequestResults? { resultsReader.results }
  var resultsFailure: GitHubFailure? { resultsReader.failure }

  func reload() {
    guard isWatched else { return }
    if case .failed = bounds { bounds = .none }
    guard !isReading else {
      readAgain = true
      return
    }
    alignment = .idle
    startReading()
    resultsReader.reload()
  }

  private func startReading() {
    isReading = true
    let order = issueOrder()
    notify()
    tracking.record { [weak self] _ in
      self?.readReview()
      self?.readContent(order: order)
    }
  }

  private func readContent(order: Int) {
    guard isWatched else { return stopReading() }
    source.content(key.id) { [weak self] result in
      guard let self else { return }
      isReading = false
      contentAnsweredOrder = order
      switch result {
      case .success(let read):
        apply(read, order: order)
        contentOrder = order
        contentFailure = nil
        if trackedRefs.contains(where: tracking.lacks) { tracking.record() }
      case .failure(let reason): contentFailure = reason
      }
      if readAgain {
        readAgain = false
        reload()
      }
      resolveBounds()
      alignHeads()
      notify()
      followResultsHead()
    }
  }

  func alignHeads() {
    guard !isReading, !isReadingReview else { return }
    guard let content, let review, content.headCommit != review.headCommit else {
      alignment = .idle
      return
    }
    let heads: Set = [content.headCommit, review.headCommit]
    var seen = heads
    if case .aligning(let start, let seenBefore) = alignment {
      guard contentAnsweredOrder > start, reviewAnsweredOrder > start else { return }
      guard contentOrder > start, reviewOrder > start, !heads.isSubset(of: seenBefore) else {
        return alignment = .stopped
      }
      seen.formUnion(seenBefore)
    }
    guard isWatched else { return alignment = .idle }
    alignment = .aligning(start: issueOrder(), seen: seen)
    startReading()
  }

  var stoppedAligning: Bool {
    guard let content, let review, content.headCommit != review.headCommit else { return false }
    return alignment == .stopped
  }

  private func stopReading() {
    isReading = false
    readAgain = false
    notify()
  }

  func issueOrder() -> Int {
    nextOrder += 1
    return nextOrder
  }

  private func apply(_ read: GitHubPullRequestContent, order: Int) {
    content = read
    for file in read.files where (viewedOrder[file.path] ?? 0) < order {
      viewed[file.path] = file.isViewed
      viewedOrder[file.path] = order
    }
  }

  private func resolveBounds() {
    guard isWatched, let content, let repo else { return }
    let ends = Ends(base: content.baseCommit, head: content.headCommit)
    guard bounds.ends != ends else { return }
    bounds = .fetching(ends)
    mergeBase(ends, in: repo, fetched: false)
  }

  private func mergeBase(_ ends: Ends, in repo: GitRepo, fetched: Bool) {
    repo.mergeBase(ends.base, ends.head) { [weak self] found in
      guard let self, bounds == .fetching(ends) else { return }
      switch found {
      case .found(let mergeBase):
        repo.renames(from: mergeBase, to: ends.head) { [weak self] renames in
          guard let self, bounds == .fetching(ends) else { return }
          bounds =
            renames.map {
              .ready(ends, DiffEnds(mergeBase: mergeBase, head: ends.head, renames: $0))
            }
            ?? .failed(ends, .unreadable)
          notify()
        }
      case .missingCommit:
        guard isWatched else {
          bounds = .none
          return
        }
        guard !fetched, let remote = fetchRemote else {
          bounds = .failed(ends, .commitsMissing)
          return notify()
        }
        repo.fetch(
          commits: [ends.base, ends.head], from: remote, handle: GitRunner.Handle()
        ) { [weak self] _ in self?.mergeBase(ends, in: repo, fetched: true) }
      case .unrelated:
        bounds = .failed(ends, .unrelated)
        notify()
      case .shallow:
        bounds = .failed(ends, .commitsMissing)
        notify()
      case .failed:
        bounds = .failed(ends, .unreadable)
        notify()
      }
    }
  }
}
