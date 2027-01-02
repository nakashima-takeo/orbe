import Foundation
import OrbeEditorCore

@MainActor
final class RootFiles {
  private final class WeakRef {
    weak var value: RootFiles?
    init(_ value: RootFiles) { self.value = value }
  }

  private static var registry: [String: WeakRef] = [:]

  static func shared(for root: String) -> RootFiles {
    registry = registry.filter { $0.value.value != nil }
    if let live = registry[root]?.value { return live }
    let files = RootFiles(root: root)
    registry[root] = WeakRef(files)
    return files
  }

  let root: String
  let runner: GitRunner
  private(set) var opening: GitRepo.Opening?
  var repo: GitRepo? { opening?.repo }
  var isResolved: Bool { opening != nil }
  private(set) var spelling = GitPathSpelling.exact
  private(set) var status: GitStatus?
  private var observations: [Observation] = []
  private var rootWatcher: RepoWatcher?
  private var gitWatcher: RepoWatcher?
  private(set) var versions: [Version: Settled] = [:]
  let lineCounts = LineCounts()
  private var statusJob = RefreshJob()
  private var versionJob = RefreshJob()
  private var versionRefreshIsScheduled = false
  private var statusWaiters: [() -> Void] = []
  private var versionWaiters: [() -> Void] = []
  var queuedWrites: [QueuedWrite] = []
  var isWriting = false

  private struct RefreshJob {
    var isRunning = false
    var again = false
  }

  private struct Observation {
    weak var observer: RootFilesObserver?
    var versions: Set<Version>
    let counted: Set<CountedDiff>

    var isLive: Bool { observer != nil }
  }

  private struct LiveObservation {
    let observer: RootFilesObserver
    let versions: Set<Version>
    let counted: Set<CountedDiff>
  }

  private var blobFailures: [Version: (oid: String, count: Int)] = [:]
  static let blobFailureBudget = 3
  private static let utf8BOM = Data([0xEF, 0xBB, 0xBF])

  init(root: String, runner: GitRunner = .shared) {
    self.root = root
    self.runner = runner
    rootWatcher = watch(roots: [root], gitDirs: [])
    guard FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(".git"))
    else {
      opening = .outside
      return
    }
    open()
  }

  func reopenIfFailed() {
    guard case .failed = opening else { return }
    opening = nil
    open()
  }

  private func open() {
    GitRepo.open(cwd: root, runner: runner) { [weak self] opening in
      guard let self else { return }
      guard let repo = opening.repo else { return settle(opening) }
      guard GitWorktreeRoot.normalizedPath(repo.root) == root else { return settle(.outside) }
      repo.readPathSpelling { [weak self] in self?.manage(repo, spelling: $0) }
    }
  }

  private func settle(_ unopened: GitRepo.Opening) {
    opening = unopened
    releaseWaiters()
    notify { $0.rootFilesDidResolve(self) }
  }

  private func manage(_ repo: GitRepo, spelling: GitPathSpelling) {
    opening = .opened(repo)
    self.spelling = spelling
    let gitDirs = [repo.gitDir, repo.commonDir]
    gitWatcher = watch(roots: gitDirs, gitDirs: gitDirs)
    requestStatusRefresh()
    requestVersionRefresh()
    notify { $0.rootFilesDidResolve(self) }
  }

  func addObserver(
    _ observer: RootFilesObserver, versions: Set<Version> = [], counted: Set<CountedDiff> = []
  ) {
    prune()
    observations.append(Observation(observer: observer, versions: versions, counted: counted))
    if !versions.isEmpty { requestVersionRefresh() }
    if !counted.isEmpty { requestLineCountsRefresh() }
  }

  func setVersions(_ versions: Set<Version>, for observer: RootFilesObserver) {
    guard let index = observations.firstIndex(where: { $0.observer === observer }) else { return }
    let added = !versions.subtracting(observations[index].versions).isEmpty
    observations[index].versions = versions
    dropUnwanted()
    if added { requestVersionRefresh() }
  }

  func removeObserver(_ observer: RootFilesObserver) {
    observations.removeAll { !$0.isLive || $0.observer === observer }
    dropUnwanted()
  }

  private func prune() {
    guard observations.contains(where: { !$0.isLive }) else { return }
    observations.removeAll { !$0.isLive }
    dropUnwanted()
  }

  private var live: [LiveObservation] {
    observations.compactMap { observation in
      observation.observer.map {
        LiveObservation(observer: $0, versions: observation.versions, counted: observation.counted)
      }
    }
  }

  private var interests: Set<Version> {
    live.reduce(into: Set<Version>()) { $0.formUnion($1.versions) }
  }

  var countedDiffs: Set<CountedDiff> {
    live.reduce(into: Set<CountedDiff>()) { $0.formUnion($1.counted) }
  }

  private func dropUnwanted() {
    let wanted = interests
    versions = versions.filter { wanted.contains($0.key) }
    blobFailures = blobFailures.filter { wanted.contains($0.key) }
    lineCounts.keep(countedDiffs)
  }

  func notify(_ body: (RootFilesObserver) -> Void) {
    for observation in live { body(observation.observer) }
  }

  private func releaseWaiters() {
    let waiters = statusWaiters + versionWaiters
    statusWaiters = []
    versionWaiters = []
    for waiter in waiters { waiter() }
  }

  func requestStatusRefresh(then waiter: (() -> Void)? = nil) {
    guard repo != nil || !isResolved else {
      waiter?()
      return
    }
    if let waiter { statusWaiters.append(waiter) }
    guard repo != nil else { return }
    if statusJob.isRunning {
      statusJob.again = true
      return
    }
    refreshStatus()
  }

  private func refreshStatus() {
    guard let repo else { return }
    statusJob.isRunning = true
    let waiters = statusWaiters
    statusWaiters = []
    repo.status(comparedTo: status, spelling: spelling) { [weak self] read in
      guard let self else { return }
      publish(read)
      for waiter in waiters { waiter() }
      requestLineCountsRefresh()
      statusJob.isRunning = false
      if statusJob.again {
        statusJob.again = false
        refreshStatus()
      }
    }
  }

  private func publish(_ read: GitStatusRead) {
    guard case .changed(let status) = read else { return }
    let replaced = self.status
    self.status = status
    notify { $0.rootFilesStatusDidChange(self) }
    DispatchQueue.global(qos: .utility).async { withExtendedLifetime(replaced) {} }
  }

  func requestVersionRefresh(then waiter: (() -> Void)? = nil) {
    guard repo != nil || !isResolved else {
      waiter?()
      return
    }
    if let waiter { versionWaiters.append(waiter) }
    guard repo != nil else { return }
    if versionJob.isRunning {
      versionJob.again = true
      return
    }
    guard !versionRefreshIsScheduled else { return }
    versionRefreshIsScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      versionRefreshIsScheduled = false
      refreshVersions()
    }
  }

  private func refreshVersions() {
    guard let repo else { return }
    versionJob.isRunning = true
    let waiters = versionWaiters
    versionWaiters = []
    let interests = self.interests
    let index = interests.filter { $0.revision == .index }.map(\.path).sorted()
    let head = interests.filter { $0.revision == .head }.map(\.path).sorted()
    repo.indexEntries(relativePaths: index, spelling: spelling) { [weak self] indexOIDs in
      repo.headEntries(relativePaths: head) { [weak self] headOIDs in
        guard let self else { return }
        var changed: [Version] = []
        var fetch: [(version: Version, oid: String)] = []
        let ordered = interests.sorted {
          $0.path != $1.path ? $0.path < $1.path : $0.revision == .index
        }
        for version in ordered {
          guard let oids = version.revision == .index ? indexOIDs : headOIDs else {
            if versions[version] == nil {
              versions[version] = .failed(oid: nil)
              changed.append(version)
            }
            continue
          }
          switch oids[version.path] {
          case .file(let oid)?:
            if versions[version]?.blobOid != oid {
              fetch.append((version, oid))
            }
          case .intentToAdd?:
            blobFailures[version] = nil
            if versions[version]?.state != .intentToAdd { changed.append(version) }
            versions[version] = .intentToAdd
          case .submodule(let commit)?:
            blobFailures[version] = nil
            if versions[version]?.state != .submodule(commit) { changed.append(version) }
            versions[version] = .submodule(commit)
          case nil:
            blobFailures[version] = nil
            if versions[version]?.state != .absent { changed.append(version) }
            versions[version] = .absent
          }
        }
        fetchBlobs(fetch[...], changed: changed, waiters: waiters)
      }
    }
  }

  private func fetchBlobs(
    _ pending: ArraySlice<(version: Version, oid: String)>, changed: [Version],
    waiters: [() -> Void]
  ) {
    guard let repo, let next = pending.first else {
      finish(changed: changed, waiters: waiters)
      return
    }
    repo.blob(oid: next.oid, relativePath: next.version.path) { [weak self] data in
      guard let self else { return }
      var changed = changed
      let version = next.version
      let settled: Settled?
      if let data {
        blobFailures[version] = nil
        let body = data.starts(with: Self.utf8BOM) ? data.dropFirst(Self.utf8BOM.count) : data
        settled =
          String(data: body, encoding: .utf8).map { .text($0, oid: next.oid) }
          ?? .notText(oid: next.oid)
      } else {
        let previous = blobFailures[version]
        let count = (previous?.oid == next.oid ? previous?.count ?? 0 : 0) + 1
        blobFailures[version] = (next.oid, count)
        if count >= Self.blobFailureBudget {
          settled = .failed(oid: next.oid)
        } else if case .text = versions[version] {
          settled = nil
        } else {
          settled = .failed(oid: nil)
        }
      }
      if let settled {
        if versions[version]?.state != settled.state { changed.append(version) }
        versions[version] = settled
      }
      fetchBlobs(pending.dropFirst(), changed: changed, waiters: waiters)
    }
  }

  private func finish(changed: [Version], waiters: [() -> Void]) {
    dropUnwanted()
    for observation in live {
      for version in changed where observation.versions.contains(version) {
        observation.observer.rootFiles(self, versionDidChange: version)
      }
    }
    for waiter in waiters { waiter() }
    versionJob.isRunning = false
    if versionJob.again {
      versionJob.again = false
      refreshVersions()
    }
  }
}
