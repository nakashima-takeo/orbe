import Foundation
import OrbeSessionLog

final class AgentSessionTitleTracker {
  struct Resolution: Equatable {
    let tabId: Int
    let identity: SessionEvent.Agent
    let lookup: SessionTitleLookup
  }

  static let debounceInterval: TimeInterval = 0.25
  static let maxDebounceDelay: TimeInterval = 1.0
  static let maxIndividualWatchers = 64

  private let queue: DispatchQueue
  private let worker: SessionTitleWorker
  private var lastSnapshot: [Int: SnapshotEntry] = [:]

  init(
    roots: AgentSessionTitleReader.Roots = AgentSessionTitleReader.currentRoots(),
    onResolve: @escaping ([Resolution]) -> Void
  ) {
    let queue = DispatchQueue(label: "dev.orbe.session-title", qos: .utility)
    self.queue = queue
    worker = SessionTitleWorker(
      queue: queue,
      reader: AgentSessionTitleReader(roots: roots),
      debounceInterval: Self.debounceInterval,
      maxDebounceDelay: Self.maxDebounceDelay,
      maxIndividualWatchers: Self.maxIndividualWatchers,
      onResolve: onResolve)
  }

  deinit {
    stop()
  }

  func reconcile(tabs: [TerminalTabBody]) {
    var nextSnapshot: [Int: SnapshotEntry] = [:]
    var tracked: [TrackedSessionTab] = []
    var immediate: [SessionTitleRequest] = []

    for tab in tabs {
      guard let identity = tab.agentSlot.identity,
        AgentSessionTitleReader.isSupported(command: identity.command),
        AgentSessionTitleReader.isValidSessionId(identity.sessionId)
      else { continue }
      nextSnapshot[tab.tabId] = SnapshotEntry(key: identity, isDormant: tab.isDormant)
      let request = SessionTitleRequest(
        tabId: tab.tabId, key: identity, rawCwdHints: [tab.cwd, tab.launch.cwd])
      tracked.append(TrackedSessionTab(request: request, isDormant: tab.isDormant))

      let prior = lastSnapshot[tab.tabId]
      let wokeUp = prior?.isDormant == true && !tab.isDormant
      if prior == nil || prior?.key != identity || wokeUp {
        immediate.append(request)
      }
    }

    guard nextSnapshot != lastSnapshot else { return }
    lastSnapshot = nextSnapshot
    queue.async { [worker] in
      worker.reconcile(allTracked: tracked, immediateRequests: immediate)
    }
  }

  func refreshIfTracked(_ tab: TerminalTabBody) {
    guard !tab.isDormant, let identity = tab.agentSlot.identity else { return }
    guard let entry = lastSnapshot[tab.tabId], !entry.isDormant, entry.key == identity else {
      return
    }
    let request = SessionTitleRequest(
      tabId: tab.tabId, key: identity, rawCwdHints: [tab.cwd, tab.launch.cwd])
    queue.async { [worker] in worker.refresh(request) }
  }

  func stop() {
    queue.async { [worker] in worker.stop() }
  }
}

extension WindowController {
  func makeSessionTitleTracker() -> AgentSessionTitleTracker {
    AgentSessionTitleTracker { [weak self] results in
      guard let self else { return }
      for result in results {
        self.controlResolveTab(result.tabId)?.terminalBody?.applySessionTitle(
          result.lookup, for: result.identity)
      }
    }
  }

  func wireSessionTitle(of body: TerminalTabBody, in tab: WorkspaceTab) {
    body.onEndedTitleChange = { [weak self, weak tab] in
      if let self, let tab { keep(tab) }
    }
    body.onHookReport = { [weak self, weak body] in
      if let self, let body { sessionTitleTracker?.refreshIfTracked(body) }
    }
  }

  func syncSessionTitles() {
    sessionTitleTracker?.reconcile(tabs: store.allTabs().compactMap(\.tab.terminalBody))
  }

  func tabDidChangeTitle(_ tab: WorkspaceTab?, in workspace: Workspace?) {
    if let tab, let workspace { emitDisplayTitleIfNeeded(for: tab, in: workspace) }
    refreshChrome()
  }

  func emitDisplayTitleIfNeeded(for tab: WorkspaceTab, in workspace: Workspace) {
    guard let previous = lastEmittedTitles[tab.id] else { return }
    let current = tab.displayTitle(workspaceRoot: workspace.rootPath)
    guard current != previous else { return }
    lastEmittedTitles[tab.id] = current
    ControlServer.shared.emit(.title(tabId: tab.id, title: current))
  }

  func syncLastEmittedTitles(in workspace: Workspace) {
    for tab in store.allTabs(in: workspace) {
      lastEmittedTitles[tab.id] = tab.displayTitle(workspaceRoot: workspace.rootPath)
    }
  }

  func removeLastEmittedTitles(for tabIds: [Int]) {
    for id in tabIds { lastEmittedTitles.removeValue(forKey: id) }
  }
}

private struct SnapshotEntry: Equatable {
  let key: SessionEvent.Agent
  let isDormant: Bool
}

private struct SessionTitleRequest {
  let tabId: Int
  let key: SessionEvent.Agent
  let rawCwdHints: [String]
}

private struct TrackedSessionTab {
  let request: SessionTitleRequest
  let isDormant: Bool
}

private struct SessionTitleDebounceState {
  let first: Date
  var last: Date
  var timer: DispatchWorkItem?

  func due(debounce: TimeInterval, maxDelay: TimeInterval) -> Date {
    min(last.addingTimeInterval(debounce), first.addingTimeInterval(maxDelay))
  }
}

private final class SessionTitleWorker {
  private let queue: DispatchQueue
  private let reader: AgentSessionTitleReader
  private let debounceInterval: TimeInterval
  private let maxDebounceDelay: TimeInterval
  private let maxIndividualWatchers: Int
  private let onResolve: ([AgentSessionTitleTracker.Resolution]) -> Void

  private var stopped = false
  private var liveTabsByKey: [SessionEvent.Agent: [SessionTitleRequest]] = [:]
  private var codexWatcher: VNodePathWatcher?
  private var codexDebounce: SessionTitleDebounceState?
  private var individualWatchers: [SessionEvent.Agent: VNodePathWatcher] = [:]
  private var individualDebounces: [SessionEvent.Agent: SessionTitleDebounceState] = [:]

  init(
    queue: DispatchQueue,
    reader: AgentSessionTitleReader,
    debounceInterval: TimeInterval,
    maxDebounceDelay: TimeInterval,
    maxIndividualWatchers: Int,
    onResolve: @escaping ([AgentSessionTitleTracker.Resolution]) -> Void
  ) {
    self.queue = queue
    self.reader = reader
    self.debounceInterval = debounceInterval
    self.maxDebounceDelay = maxDebounceDelay
    self.maxIndividualWatchers = maxIndividualWatchers
    self.onResolve = onResolve
  }

  func reconcile(allTracked: [TrackedSessionTab], immediateRequests: [SessionTitleRequest]) {
    guard !stopped else { return }
    var nextLive: [SessionEvent.Agent: [SessionTitleRequest]] = [:]
    var activeClaude: Set<String> = []
    var activeAgy: Set<String> = []

    for item in allTracked {
      let key = item.request.key
      if key.command == "claude" { activeClaude.insert(key.sessionId) }
      if key.command == "agy" { activeAgy.insert(key.sessionId) }
      if !item.isDormant { nextLive[key, default: []].append(item.request) }
    }

    liveTabsByKey = nextLive
    reader.prune(activeClaudeIds: activeClaude, activeAgyIds: activeAgy)

    // 監視を始める前に読むと、その間に CLI が書いた更新を取りこぼす。
    syncCodexWatcher()
    syncIndividualWatchers()
    if !immediateRequests.isEmpty { deliver(resolveImmediate(immediateRequests)) }
  }

  func refresh(_ request: SessionTitleRequest) {
    guard !stopped else { return }
    if var list = liveTabsByKey[request.key],
      let idx = list.firstIndex(where: { $0.tabId == request.tabId })
    {
      list[idx] = request
      liveTabsByKey[request.key] = list
    }
    var result = resolve(request)
    // 監視先を替え終わるまでに CLI が書いた更新は、もう一度読まないと取りこぼす。
    if request.key.command == "claude", reattachIndividualWatcherIfNeeded(for: request.key) {
      result = resolve(request)
    }
    deliver([result])
  }

  private func resolveImmediate(_ requests: [SessionTitleRequest])
    -> [AgentSessionTitleTracker.Resolution]
  {
    var results = requests.map(resolve)
    var reattached: Set<SessionEvent.Agent> = []
    for request in requests where request.key.command == "claude" {
      if reattachIndividualWatcherIfNeeded(for: request.key) {
        reattached.insert(request.key)
      }
    }
    // 監視先を替え終わるまでに CLI が書いた更新は、もう一度読まないと取りこぼす。
    if !reattached.isEmpty {
      for i in requests.indices where reattached.contains(requests[i].key) {
        results[i] = resolve(requests[i])
      }
    }
    return results
  }

  func stop() {
    guard !stopped else { return }
    stopped = true
    codexDebounce?.timer?.cancel()
    codexDebounce = nil
    codexWatcher?.cancel()
    codexWatcher = nil
    for state in individualDebounces.values { state.timer?.cancel() }
    individualDebounces.removeAll()
    for watcher in individualWatchers.values { watcher.cancel() }
    individualWatchers.removeAll()
    liveTabsByKey.removeAll()
  }

  private func resolve(_ request: SessionTitleRequest) -> AgentSessionTitleTracker.Resolution {
    let lookup = reader.lookup(
      command: request.key.command, sessionId: request.key.sessionId, cwdHints: request.rawCwdHints)
    return AgentSessionTitleTracker.Resolution(
      tabId: request.tabId, identity: request.key, lookup: lookup)
  }

  private func deliver(_ results: [AgentSessionTitleTracker.Resolution]) {
    guard !stopped, !results.isEmpty else { return }
    let callback = onResolve
    DispatchQueue.main.async { callback(results) }
  }

  private func syncCodexWatcher() {
    if liveTabsByKey.keys.contains(where: { $0.command == "codex" }) {
      guard codexWatcher == nil else { return }
      let watcher = VNodePathWatcher(
        targetPath: reader.roots.codexSessionIndexURL.path, queue: queue
      ) { [weak self] in self?.scheduleCodexReload() }
      codexWatcher = watcher
      watcher.start()
    } else {
      codexDebounce?.timer?.cancel()
      codexDebounce = nil
      codexWatcher?.cancel()
      codexWatcher = nil
    }
  }

  private func syncIndividualWatchers() {
    for key in individualWatchers.keys where liveTabsByKey[key] == nil {
      individualDebounces.removeValue(forKey: key)?.timer?.cancel()
      individualWatchers.removeValue(forKey: key)?.cancel()
    }
    for key in Array(individualWatchers.keys) where key.command == "claude" {
      reattachIndividualWatcherIfNeeded(for: key)
    }
    guard individualWatchers.count < maxIndividualWatchers else { return }
    let candidates = liveTabsByKey.keys
      .filter { ($0.command == "claude" || $0.command == "agy") && individualWatchers[$0] == nil }
      .sorted { lhs, rhs in
        (liveTabsByKey[lhs]?.map(\.tabId).min() ?? .max)
          < (liveTabsByKey[rhs]?.map(\.tabId).min() ?? .max)
      }
    for key in candidates {
      guard individualWatchers.count < maxIndividualWatchers else { break }
      guard let target = individualWatchTarget(for: key) else { continue }
      installIndividualWatcher(for: key, targetPath: target)
    }
  }

  @discardableResult
  private func reattachIndividualWatcherIfNeeded(for key: SessionEvent.Agent) -> Bool {
    guard let existing = individualWatchers[key],
      let desired = individualWatchTarget(for: key),
      existing.targetPath != desired
    else { return false }
    existing.cancel()
    installIndividualWatcher(for: key, targetPath: desired)
    return true
  }

  private func individualWatchTarget(for key: SessionEvent.Agent) -> String? {
    switch key.command {
    case "claude":
      let hints = liveTabsByKey[key]?.flatMap(\.rawCwdHints) ?? []
      return reader.claudeWatchTarget(sessionId: key.sessionId, cwdHints: hints)
    case "agy":
      return reader.agyWatchTarget(sessionId: key.sessionId)
    default:
      return nil
    }
  }

  private func installIndividualWatcher(for key: SessionEvent.Agent, targetPath: String) {
    let watcher = VNodePathWatcher(targetPath: targetPath, queue: queue) { [weak self] in
      self?.scheduleIndividualReload(for: key)
    }
    individualWatchers[key] = watcher
    watcher.start()
  }

  private func reschedule(
    _ state: inout SessionTitleDebounceState?, action: @escaping () -> Void
  ) {
    let now = Date()
    var next = state ?? SessionTitleDebounceState(first: now, last: now, timer: nil)
    next.last = now
    next.timer?.cancel()
    let due = next.due(debounce: debounceInterval, maxDelay: maxDebounceDelay)
    let work = DispatchWorkItem(block: action)
    next.timer = work
    state = next
    queue.asyncAfter(deadline: .now() + max(0, due.timeIntervalSince(now)), execute: work)
  }

  private func scheduleCodexReload() {
    guard !stopped else { return }
    reschedule(&codexDebounce) { [weak self] in
      guard let self else { return }
      self.codexDebounce = nil
      guard !self.stopped else { return }
      let requests = self.liveTabsByKey
        .filter { $0.key.command == "codex" }
        .values.flatMap { $0 }
        .sorted { $0.tabId < $1.tabId }
      self.deliver(requests.map(self.resolve))
    }
  }

  private func scheduleIndividualReload(for key: SessionEvent.Agent) {
    guard !stopped else { return }
    var current = individualDebounces[key]
    reschedule(&current) { [weak self] in
      guard let self else { return }
      self.individualDebounces.removeValue(forKey: key)
      guard !self.stopped, let requests = self.liveTabsByKey[key], !requests.isEmpty else { return }
      let sorted = requests.sorted { $0.tabId < $1.tabId }
      var results = sorted.map(self.resolve)
      if key.command == "claude", self.reattachIndividualWatcherIfNeeded(for: key) {
        results = sorted.map(self.resolve)
      }
      self.deliver(results)
    }
    individualDebounces[key] = current
  }
}
