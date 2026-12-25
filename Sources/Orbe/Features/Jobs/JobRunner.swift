import Foundation
import OrbeJobCore

@MainActor
final class JobRunner {
  enum Phase: Equatable {
    case preparing
    case ready
    case unavailable(String)
  }

  static let saveRetryInterval: TimeInterval = 10

  let store: JobStore
  let now: () -> Date
  let clock: TimerClock
  let readTimeZone: () -> TimeZone
  let extensionCatalog: (UUID) -> HarnessExtensionRuntimeView?
  let workspaceFolder: (UUID) -> String?

  var phase = Phase.preparing
  var isQuitting = false
  var readyWaiters: [() -> Void] = []
  var idleWaiters: [() -> Void] = []

  private(set) var runs = ActiveJobRuns()
  private(set) var savedRuns: [UUID: JobRun] = [:]
  private var unsavedAttempts: [StepAttemptEvent] = []
  var unsavedChecks: [WatchCheckEvent] = []
  var eventTriggers: [TriggerAddress: EventTrigger] = [:]
  var areEventTriggersOutdated = false
  private(set) var isUnsaved = false

  var commands: [StepAddress: RunningCommand] = [:]
  var checks: [TriggerAddress: RunningCheck] = [:]
  var subjobTimeouts: [StepAddress: () -> Void] = [:]
  var runWaiters: [UUID: RunWaiter] = [:]
  let launchQueue = DispatchQueue(label: "dev.orbe.jobs.launch", qos: .userInitiated)

  private var hasRunsToStart = false
  private var followUps: [() -> Void] = []
  private var isFollowingUp = false
  private var timer: DispatchSourceTimer?
  private var cancelSaveRetry: (() -> Void)?

  var localTimeZone: TimeZone
  var isTimeZoneOutdated = false
  var timeZoneObserver: NSObjectProtocol?
  var clockObserver: NSObjectProtocol?
  var nextEvaluation = Date.distantPast
  var cancelLaunchRetry: (() -> Void)?

  init(
    folder: URL? = nil, now: @escaping () -> Date = { Date() }, clock: TimerClock = .uptime,
    localTimeZone: @escaping () -> TimeZone = { .current },
    extensionCatalog: @escaping (UUID) -> HarnessExtensionRuntimeView?,
    workspaceFolder: @escaping (UUID) -> String?
  ) {
    self.now = now
    self.clock = clock
    readTimeZone = localTimeZone
    self.localTimeZone = localTimeZone()
    self.extensionCatalog = extensionCatalog
    self.workspaceFolder = workspaceFolder
    var onFault: ((String) -> Void)?
    store = JobStore.open(folder: folder, now: now()) { onFault?($0) }
    onFault = { [weak self] in self?.abandon($0) }
    timeZoneObserver = NotificationCenter.default.addObserver(
      forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.timeZoneChanged() } }
    clockObserver = NotificationCenter.default.addObserver(
      forName: .NSSystemClockDidChange, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.clockChanged() } }
    store.whenSettled { [weak self] in self?.recover() }
  }
}

extension JobRunner {
  func perform<T>(
    _ change: (inout ActiveJobRuns, inout JobStateChanges) throws -> T
  ) throws -> T {
    try prepareForOperation(at: currentTime())
    var next = runs
    var changes = JobStateChanges()
    let result = try change(&next, &changes)
    let started = try startAndSave(next, adding: changes)
    for planned in changes.plannedRuns.values {
      nextEvaluation = min(nextEvaluation, planned.startsAt)
    }
    follow(started)
    return result
  }

  func prepareForOperation(at time: Date) throws {
    try requireReady()
    if isUnsaved || runs.nextWaitDeadline.map({ $0 <= time }) == true { try advanceOrThrow() }
    try launchDue(at: time)
  }

  func advanceOrThrow() throws {
    follow(try startAndSave(runs, adding: JobStateChanges()))
  }

  func advance(
    recording attempts: [StepAttemptEvent] = [], checks: [WatchCheckEvent] = [],
    _ change: (inout ActiveJobRuns) -> Void = { _ in }
  ) {
    guard phase == .ready else { return }
    var next = runs
    change(&next)
    do {
      follow(try startAndSave(next, adding: JobStateChanges(attempts: attempts, checks: checks)))
    } catch {
      guard phase == .ready else { return }
      NSLog("%@", "[jobs] failed to save runs, retrying: \(error)")
      runs = next
      unsavedAttempts += attempts
      unsavedChecks += checks
      isUnsaved = true
      if cancelSaveRetry == nil {
        let retryAt = clock.now() + Self.saveRetryInterval
        cancelSaveRetry = clock.schedule(retryAt, .main) { [weak self] in
          self?.cancelSaveRetry = nil
          self?.advance()
        }
      }
      follow([])
    }
  }

  func startAndSave(
    _ changed: ActiveJobRuns, adding changes: JobStateChanges
  ) throws -> [StepAddress] {
    var next = changed
    var changes = changes
    var started: [StepAddress] = []
    if !isQuitting {
      let capacities = Dictionary(
        uniqueKeysWithValues: try store.resources().map { ($0.name, $0.capacity) })
      started = next.startReady(capacities: capacities, now: now())
    }
    for step in started { decideFolder(of: step.run, in: &next) }
    changes.attempts += started.filter { next.recordsAttempts(of: $0) }.map(StepAttemptEvent.began)
    try save(next, adding: changes)
    return started
  }

  func record(_ changes: JobStateChanges, then body: () -> Void) throws {
    let hadUnsaved = isUnsaved
    try save(runs, adding: changes)
    body()
    if hadUnsaved { advance() }
  }

  private func save(_ next: ActiveJobRuns, adding changes: JobStateChanges) throws {
    var next = next
    var changes = changes
    let accepted = changes.runs.count
    let ended = try takeEndedRuns(from: &next, &changes)
    noteRuns(next, in: &changes)
    let hasAccepted = changes.runs.count > accepted
    let changed = ended + next.runs.filter { savedRuns[$0.id] != $0 }
    changes.runs = Self.callersFirst(changes.runs + changed)
    changes.attempts = unsavedAttempts + changes.attempts
    changes.checks = unsavedChecks + changes.checks
    if changes != JobStateChanges() { try store.save(changes, now: now()) }
    for run in changes.runs { savedRuns[run.id] = run.isEnded ? nil : run }
    for (address, state) in changes.triggers {
      eventTriggers[address]?.state = state
      reportStop(of: address)
    }
    runs = next
    unsavedAttempts = []
    unsavedChecks = []
    isUnsaved = false
    hasRunsToStart = hasRunsToStart || hasAccepted
    cancelSaveRetry?()
    cancelSaveRetry = nil
  }

  private static func callersFirst(_ runs: [JobRun]) -> [JobRun] {
    let latest = Dictionary(runs.map { ($0.id, $0) }) { $1 }
    var placed: Set<UUID> = []
    var result: [JobRun] = []
    func place(_ id: UUID) {
      guard let run = latest[id], placed.insert(id).inserted else { return }
      if let caller = run.caller { place(caller.run) }
      result.append(run)
    }
    for run in runs { place(run.id) }
    return result
  }

  func follow(_ started: [StepAddress]) {
    followUps += started.map { step in { [weak self] in self?.begin(step) } }
    followUps.append { [weak self] in self?.stopCancelledSteps() }
    if hasRunsToStart {
      hasRunsToStart = false
      followUps.append { [weak self] in self?.advance() }
    }
    guard !isFollowingUp else { return }
    isFollowingUp = true
    while !followUps.isEmpty { followUps.removeFirst()() }
    isFollowingUp = false
    syncWatching()
    armTimer()
    notifyIfIdle()
    wakeRunWaiters()
  }

  func armTimer() {
    timer?.cancel()
    timer = nil
    guard phase == .ready, !isUnsaved, !isQuitting else { return }
    let launch = cancelLaunchRetry == nil ? nextLaunch(after: currentTime()) : nil
    guard let deadline = [runs.nextWaitDeadline, launch].compactMap(\.self).min() else { return }
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.setEventHandler { [weak self] in
      MainActor.assumeIsolated { self?.tick() }
    }
    timer.schedule(wallDeadline: .now() + max(0, deadline.timeIntervalSince(now())))
    timer.resume()
    self.timer = timer
  }

  func notifyIfIdle() {
    guard commands.isEmpty, checks.isEmpty else { return }
    let waiters = idleWaiters
    idleWaiters = []
    for body in waiters { body() }
  }

  func abandon(_ reason: String) {
    discardRuns(reason)
    for step in commands.keys { stop(step) }
    for check in checks.values { stop(check) }
  }

  func discardRuns(_ reason: String) {
    phase = .unavailable(reason)
    runs = ActiveJobRuns()
    savedRuns = [:]
    unsavedAttempts = []
    unsavedChecks = []
    timer?.cancel()
    timer = nil
    cancelSaveRetry?()
    cancelSaveRetry = nil
    cancelLaunchRetry?()
    cancelLaunchRetry = nil
    eventTriggers = [:]
    for cancel in subjobTimeouts.values { cancel() }
    subjobTimeouts = [:]
    wakeRunWaiters()
  }
}

extension JobRunner {
  private func decideFolder(of id: UUID, in runs: inout ActiveJobRuns) {
    guard let run = runs[id], run.directory == nil else { return }
    let folder: String?
    switch run.definition.location {
    case .worktree: folder = nil
    case .workspace: folder = workspaceFolder(run.workspace)
    case nil:
      folder = run.caller.map { runs[$0.run]?.directory } ?? workspaceFolder(run.workspace)
    }
    if let folder { runs.update(id) { $0.setDirectory(folder) } }
  }

  func requireReady() throws {
    switch phase {
    case .preparing:
      throw JobStoreError.unavailable(
        store.unavailableReason ?? "the processes left by the previous Orbe are being stopped")
    case .unavailable(let reason): throw JobStoreError.unavailable(reason)
    case .ready where isQuitting: throw JobStoreError.unavailable("Orbe is quitting")
    case .ready: return
    }
  }

  func whenReady(_ body: @escaping () -> Void) {
    if phase == .preparing { readyWaiters.append(body) } else { body() }
  }

  func settle(_ settled: Phase, restored: [JobRun] = []) {
    phase = settled
    savedRuns = Dictionary(uniqueKeysWithValues: restored.map { ($0.id, $0) })
    runs = ActiveJobRuns(restored)
  }

  func notifyReady() {
    let waiters = readyWaiters
    readyWaiters = []
    for body in waiters { body() }
  }
}

extension ActiveJobRuns {
  func recordsAttempts(of step: StepAddress) -> Bool {
    if case .command = self[step.run]?.definition.step(step.step).action { true } else { false }
  }
}
