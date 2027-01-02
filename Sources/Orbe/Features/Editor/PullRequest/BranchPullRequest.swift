import AppKit

@MainActor
protocol BranchPullRequestObserver: AnyObject {
  func branchPullRequestDidChange(_ pullRequest: BranchPullRequest)
}

@MainActor @Observable
final class BranchPullRequest {
  let root: String
  @ObservationIgnored let source: PullRequestSource
  private(set) var answer = Answer.reading { didSet { readingFailuresDidChange() } }
  private(set) var drift: Drift?
  private(set) var lookupFailure: Unavailable? { didSet { readingFailuresDidChange() } }
  weak var readingFailureDismissedState: PullRequestState?

  @ObservationIgnored private var files: RootFiles?
  @ObservationIgnored private var trackers = 0
  @ObservationIgnored private var readers = 0
  @ObservationIgnored private var publishedIsStale = true
  @ObservationIgnored private var isCheckingPublished = false
  @ObservationIgnored private var isReading = false
  @ObservationIgnored private var readAgain = false
  @ObservationIgnored var awaitingStatus = false
  @ObservationIgnored private var settlement = 0
  @ObservationIgnored var branch: String?
  @ObservationIgnored var head: String?
  @ObservationIgnored lazy var tracking = TrackingRefs { [weak self] done in
    guard let self else { return }
    trackedRefs(done)
  }
  @ObservationIgnored private var counted: (local: String, pullRequest: String)?
  @ObservationIgnored private var observers: [WeakObserver] = []

  private struct WeakObserver {
    weak var value: BranchPullRequestObserver?
  }

  private static var registry: [String: BranchPullRequest] = [:]

  private static var activation: NSObjectProtocol?

  static func shared(for root: String, source: PullRequestSource) -> BranchPullRequest {
    if let live = registry[root] { return live }
    observeActivation()
    let pullRequest = BranchPullRequest(root: root, source: source)
    registry[root] = pullRequest
    return pullRequest
  }

  private init(root: String, source: PullRequestSource) {
    self.root = root
    self.source = source
  }

  var state: PullRequestState? { if case .pullRequest(let state) = answer { state } else { nil } }

  func addObserver(_ observer: BranchPullRequestObserver) {
    observers.removeAll { $0.value == nil || $0.value === observer }
    observers.append(WeakObserver(value: observer))
  }

  func removeObserver(_ observer: BranchPullRequestObserver) {
    observers.removeAll { $0.value == nil || $0.value === observer }
  }

  func notify() {
    for observer in observers { observer.value?.branchPullRequestDidChange(self) }
  }

  private var watchers: Int { trackers + readers }

  func beginTracking() {
    trackers += 1
    if watchers == 1 { startObserving() }
  }

  func endTracking() {
    guard trackers > 0 else { return }
    trackers -= 1
    if watchers == 0 { stopObserving() }
  }

  func beginWatching() {
    readers += 1
    guard readers == 1 else { return }
    state?.addObserver(self)
    state?.beginWatching()
    if watchers == 1 { startObserving() } else { checkPublishedIfStale() }
  }

  func endWatching() {
    guard readers > 0 else { return }
    readers -= 1
    guard readers == 0 else { return }
    state?.removeObserver(self)
    state?.endWatching()
    if watchers == 0 { stopObserving() }
  }

  private func startObserving() {
    let files = RootFiles.shared(for: root)
    self.files = files
    files.addObserver(self)
    SourceControl.shared(for: root).addObserver(self)
    reload()
  }

  private func stopObserving() {
    files?.removeObserver(self)
    files = nil
    SourceControl.shared(for: root).removeObserver(self)
  }

  private static func observeActivation() {
    guard activation == nil else { return }
    activation = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        for pullRequest in registry.values where pullRequest.watchers > 0 {
          pullRequest.lookUpPullRequest()
        }
      }
    }
  }

  func reload() {
    publishedIsStale = true
    lookUpPullRequest()
  }

  func reopenRepositoryIfFailed() {
    guard case .unavailable(.repositoryFailed) = answer, let files else { return }
    files.reopenIfFailed()
    if !files.isResolved { settle(.reading) }
  }

  private func lookUpPullRequest() {
    guard watchers > 0, let files else { return }
    awaitingStatus = false
    let repo: GitRepo
    switch files.opening {
    case nil: return
    case .opened(let opened): repo = opened
    case .outside:
      branch = nil
      return settle(.unavailable(.notGit))
    case .failed(let failure):
      branch = nil
      return settle(.unavailable(.repositoryFailed(failure)))
    }
    guard let status = files.status else {
      awaitingStatus = true
      return
    }
    guard let name = status.branch?.name else {
      branch = nil
      return settle(.unavailable(.detached))
    }
    head = status.branch?.commit
    if name != branch {
      branch = name
      settle(.reading)
    }
    if isReading {
      readAgain = true
      return
    }
    isReading = true
    tracking.record { [weak self] moved in
      if moved { self?.publishedIsStale = true }
      repo.defaultBranch { [weak self] remoteDefault in
        self?.lookUp(name, in: repo, remoteDefault: remoteDefault)
      }
    }
  }

  private func lookUp(_ name: String, in repo: GitRepo, remoteDefault: String) {
    guard watchers > 0 else { return stopReading() }
    let defaultBranch = GitRemoteBranchRef.originLocalName(remoteDefault)
    guard name != defaultBranch else {
      finish(.unavailable(.defaultBranch), name)
      return
    }
    source.branchPullRequests(repo, name) { [weak self] found in
      guard let self else { return }
      switch found.branches[name] {
      case nil: failed(.failed(.reason("")), name)
      case .unavailable(.unverified)?: failed(.unverified, name)
      case .unavailable(let reason)?: finish(.unavailable(Self.unavailable(reason)), name)
      case .gitHub(_, .failure(let reason))?: failed(.failed(reason), name)
      case .gitHub(let ref, .success(let pullRequests))?:
        let open = pullRequests.first { $0.state == "OPEN" }
        if let id = open?.url.flatMap(GitHubItemID.init(pullRequestURL:)) {
          let state = PullRequestState.shared(
            for: PullRequestState.Key(commonDir: repo.commonDir, id: id), source: source)
          state.attach(
            repo: repo, fetchRemote: Self.remote(of: id.repo, in: found.ledger),
            headRemote: Self.remote(of: ref.repo, in: found.ledger))
          finish(.pullRequest(state), name)
        } else {
          noPullRequest(ref, name: name)
        }
      }
    }
  }

  private func noPullRequest(_ ref: GitHubBranchRef, name: String) {
    if case .noPullRequest(let current) = answer, current.branch == name, current.ref == ref {
      finish(nil, name)
    } else {
      let creation = Creation(branch: name, ref: ref, published: .checking)
      guard let settled = finish(.noPullRequest(creation), name), settled == settlement else {
        return
      }
      publishedIsStale = true
    }
    checkPublishedIfStale()
  }

  private func checkPublishedIfStale() {
    guard readers > 0, publishedIsStale, !isCheckingPublished,
      case .noPullRequest(let creation) = answer
    else { return }
    publishedIsStale = false
    isCheckingPublished = true
    let settled = settlement
    source.branchExists(creation.ref) { [weak self] exists in
      guard let self else { return }
      isCheckingPublished = false
      if settlement == settled, !publishedIsStale, case .noPullRequest(var current) = answer {
        switch exists {
        case .success(true): current.published = .yes
        case .success(false): current.published = .no
        case .failure: current.published = .unknown
        }
        if answer != .noPullRequest(current) { answer = .noPullRequest(current) }
      }
      checkPublishedIfStale()
    }
  }

  @discardableResult
  private func finish(_ next: Answer?, _ name: String) -> Int? {
    guard watchers > 0 else {
      stopReading()
      return nil
    }
    isReading = false
    let current = files?.status?.branch?.name
    var settled: Int?
    if name == current, let next {
      settle(next)
      settled = settlement
    }
    if readAgain || name != current {
      readAgain = false
      lookUpPullRequest()
    }
    return settled
  }

  private func failed(_ reason: Unavailable, _ name: String) {
    guard watchers > 0 else { return stopReading() }
    guard case .pullRequest = answer else {
      finish(.unavailable(reason), name)
      return
    }
    finish(nil, name)
    if case .pullRequest = answer { lookupFailure = reason }
  }

  private func stopReading() {
    isReading = false
    readAgain = false
  }

  private func settle(_ next: Answer) {
    settlement += 1
    lookupFailure = nil
    let previous = state
    if answer != next { answer = next }
    let current = state
    if previous !== current {
      if readers > 0 {
        previous?.removeObserver(self)
        previous?.endWatching()
        current?.addObserver(self)
        current?.beginWatching()
      }
      counted = nil
      notify()
    }
    countDrift()
  }

  func countDrift() {
    guard let prHead = state?.content?.headCommit else {
      counted = nil
      drift = nil
      return
    }
    let local = head
    if let counted, counted.local == local, counted.pullRequest == prHead { return }
    guard let local, let repo = files?.repo else {
      counted = nil
      drift = .differs
      return
    }
    guard !repo.isShallow else {
      counted = nil
      drift = local == prHead ? .inSync : .differs
      return
    }
    counted = (local, prHead)
    repo.counts(local, against: prHead) { [weak self] counts in
      guard let self, counted?.local == local, counted?.pullRequest == prHead else { return }
      guard let counts else {
        counted = nil
        drift = .differs
        return
      }
      drift =
        counts.ahead == 0 && counts.behind == 0
        ? .inSync : .diverged(ahead: counts.ahead, behind: counts.behind)
    }
  }

  private func trackedRefs(_ completion: @escaping ((repo: GitRepo, refs: [String])?) -> Void) {
    guard let repo = files?.repo, let branch else { return completion(nil) }
    repo.pushTracking(ofBranch: branch) { [weak self] push in
      guard let self else { return }
      var refs: [String] = []
      if case .ref(let ref)? = push { refs.append(ref) }
      if let base = state?.baseTrackingRef { refs.append(base) }
      completion((repo, refs))
    }
  }
}
