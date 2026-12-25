import AppKit

@MainActor
final class ScmAutoFetch {
  private struct Wanting {
    weak var panel: ScmPanel?
  }

  private final class Yielded {
    let start: () -> Void

    init(_ start: @escaping () -> Void) {
      self.start = start
    }
  }

  private(set) var rules: ScmAutoFetchRules
  private var running: RootFiles.Write?
  private var yielded: [Yielded] = []
  private var wanting: [Wanting] = []
  private var timer: DispatchWorkItem?

  private static var registry: [String: ScmAutoFetch] = [:]
  private static var activation: [NSObjectProtocol] = []

  static func shared(for repo: GitRepo) -> ScmAutoFetch {
    let key = GitWorktreeRoot.normalizedPath(repo.commonDir)
    if let live = registry[key] { return live }
    observeActivation()
    let fetcher = ScmAutoFetch(isAppActive: NSApplication.shared.isActive)
    registry[key] = fetcher
    return fetcher
  }

  private init(isAppActive: Bool) {
    rules = ScmAutoFetchRules(isAppActive: isAppActive)
  }

  private static func observeActivation() {
    guard activation.isEmpty else { return }
    let center = NotificationCenter.default
    activation = [
      NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
    ]
    .map { name in
      center.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated {
          let active = name == NSApplication.didBecomeActiveNotification
          for fetcher in registry.values {
            fetcher.rules.isAppActive = active
            if active { fetcher.checkBlock() }
            fetcher.schedule()
          }
        }
      }
    }
  }

  func setWanted(_ wanted: Bool, by panel: ScmPanel) {
    wanting.removeAll { $0.panel == nil }
    let isWanting = wanting.contains { $0.panel === panel }
    guard wanted != isWanting else { return }
    if wanted {
      wanting.append(Wanting(panel: panel))
      checkBlock()
    } else {
      wanting.removeAll { $0.panel === panel }
    }
    schedule()
  }

  func remoteRefsMayHaveMoved(by panel: ScmPanel) {
    guard wanting.contains(where: { $0.panel === panel }) else { return }
    checkBlock()
  }

  func humanWillStart() {
    cancelTimer()
    rules.humanWillStart()
  }

  func yield(then start: @escaping () -> Void) -> (() -> Void)? {
    guard rules.isRunning else { return nil }
    let waiting = Yielded(start)
    yielded.append(waiting)
    running?.cancel()
    return { [weak self] in self?.yielded.removeAll { $0 === waiting } }
  }

  func networkStepDidFinish(_ step: SourceControl.NetworkStep, _ failure: GitWriteFailure?) {
    rules.networkStepDidFinish(step, failure, at: Date())
  }

  func humanDidFinish() {
    rules.humanDidFinish()
    schedule()
  }

  private func schedule() {
    cancelTimer()
    rules.isWanted = wanting.contains { $0.panel != nil }
    guard let delay = rules.delay(at: Date()) else { return }
    let item = DispatchWorkItem { [weak self] in self?.fire() }
    timer = item
    DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay, execute: item)
  }

  private func cancelTimer() {
    timer?.cancel()
    timer = nil
  }

  private var wantingFiles: RootFiles? {
    wanting.lazy.compactMap({ $0.panel?.liveFiles }).first
  }

  private func fire() {
    timer = nil
    guard !rules.isRunning, rules.humans == 0, let files = wantingFiles else { return }
    rules.backgroundDidStart()
    running = files.fetch(
      attended: false, onProgress: { _ in },
      completion: { [weak self] failure in self?.backgroundDidFinish(failure, in: files) })
  }

  private func backgroundDidFinish(_ failure: GitWriteFailure?, in files: RootFiles) {
    running = nil
    rules.backgroundDidFinish(failure, at: Date())
    if rules.isBlocked, let repo = files.repo {
      let block = rules.blocks
      repo.remoteTrackingRefs { [weak self] refs in
        guard let refs else { return }
        self?.rules.refsAtBlockWereRead(refs, block: block)
      }
    }
    let starts = yielded.map(\.start)
    yielded = []
    for start in starts { start() }
    schedule()
  }

  private func checkBlock() {
    guard rules.isBlocked, let repo = wantingFiles?.repo else { return }
    let block = rules.blocks
    repo.remoteTrackingRefs { [weak self] refs in
      guard let self, let refs, rules.refsWereRead(refs, block: block) else { return }
      schedule()
    }
  }
}

struct ScmAutoFetchRules {
  static let interval: TimeInterval = 180

  private(set) var lastFinished: Date?
  private(set) var isRunning = false
  private(set) var isBlocked = false
  private(set) var blocks = 0
  private(set) var refsAtBlock: [String: String]?
  private(set) var humans = 0
  var isAppActive: Bool
  var isWanted = false

  init(isAppActive: Bool) {
    self.isAppActive = isAppActive
  }

  func delay(at now: Date) -> TimeInterval? {
    guard isWanted, isAppActive, !isBlocked, humans == 0, !isRunning else { return nil }
    guard let lastFinished else { return 0 }
    return max(0, lastFinished.addingTimeInterval(Self.interval).timeIntervalSince(now))
  }

  mutating func backgroundDidStart() {
    isRunning = true
  }

  mutating func humanWillStart() {
    humans += 1
  }

  mutating func humanDidFinish() {
    humans -= 1
  }

  mutating func networkStepDidFinish(
    _ step: SourceControl.NetworkStep, _ failure: GitWriteFailure?, at now: Date
  ) {
    let talked: Bool
    let integrated: Bool
    switch failure {
    case nil:
      talked = true
      integrated = Self.integrates(step)
    case .conflicted?:
      talked = true
      integrated = true
    case .pushRejected?, .remoteRefused?:
      talked = true
      integrated = false
    case .cancelled?, .notManaged?, .authentication?, .unknownHostKey?, .operationInProgress?,
      .noUpstream?, .upstreamGone?, .noPushDestination?, .detached?, .conflictsRemain?,
      .contentMismatch?, .headPushed?, .shallowBoundary?, .unsupportedForPartial?, .reason?:
      talked = false
      integrated = false
    }
    if talked { unblock() }
    if integrated { lastFinished = now }
  }

  private static func integrates(_ step: SourceControl.NetworkStep) -> Bool {
    switch step {
    case .pull, .fetch: true
    case .push: false
    }
  }

  mutating func backgroundDidFinish(_ failure: GitWriteFailure?, at now: Date) {
    isRunning = false
    switch failure {
    case .cancelled?: break
    case .authentication?, .unknownHostKey?:
      isBlocked = true
      blocks += 1
      refsAtBlock = nil
    default: lastFinished = now
    }
  }

  mutating func refsAtBlockWereRead(_ refs: [String: String], block: Int) {
    guard isBlocked, block == blocks, refsAtBlock == nil else { return }
    refsAtBlock = refs
  }

  mutating func refsWereRead(_ refs: [String: String], block: Int) -> Bool {
    guard isBlocked, block == blocks, let refsAtBlock, refs != refsAtBlock else { return false }
    unblock()
    return true
  }

  private mutating func unblock() {
    isBlocked = false
    refsAtBlock = nil
  }
}
