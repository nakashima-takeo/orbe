import Foundation
import OrbeJobCore
import os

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
  let harness: JobConversations
  let windowUsage: () -> WorktreeUsage
  let git = JobWorktrees()

  var phase = Phase.preparing
  var isQuitting = false
  var isAwaitingTabs = false {
    didSet { if oldValue, !isAwaitingTabs { tick() } }
  }
  var startsWork: Bool { !isQuitting && !isAwaitingTabs }
  var readyWaiters: [() -> Void] = []
  var idleWaiters: [() -> Void] = []

  private(set) var runs = ActiveJobRuns()
  private(set) var savedRuns: [UUID: JobRun] = [:]
  private(set) var runningSince: [UUID: Date] = [:]
  private(set) var heldSince: [UUID: Date] = [:]
  var unsaved = JobStateChanges()
  var eventTriggers: [TriggerAddress: EventTrigger] = [:]
  var areEventTriggersOutdated = false
  private(set) var isUnsaved = false

  var commands: [StepAddress: RunningCommand] = [:]
  var conversations: [RunningConversation] = []
  var conversationsToRelease: Set<UUID> = []
  var isConversationCleanupScheduled = false
  var checks: [TriggerAddress: RunningCheck] = [:]
  var subjobTimeouts: [StepAddress: () -> Void] = [:]
  private(set) var worktrees: [UUID: JobWorktree] = [:]
  var creations: [UUID: WorktreeCreation] = [:]
  var reclaimingRepositories: Set<String> = []
  var cancelReclaimRetry: (() -> Void)?
  var leftoverProcesses: [LeftoverProcesses] = []
  var runWaiters: [UUID: RunWaiter] = [:]
  var onNotice: ((JobNotice) -> Void)?
  var onWaitBegan: ((ConversationWait) -> Void)?
  var onWaitUpdated: (() -> Void)?
  var onWaitEnded: ((ConversationWait) -> Void)?
  var onConversationsReleased: ((_ usedByEndedRuns: Set<UUID>) -> Void)?
  var onRunResumed: ((_ run: UUID) -> Void)?
  var onJobsChanged: (() -> Void)?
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
    workspaceFolder: @escaping (UUID) -> String?,
    windowUsage: @escaping () -> WorktreeUsage, harness: JobConversations
  ) {
    self.now = now
    self.clock = clock
    readTimeZone = localTimeZone
    self.localTimeZone = localTimeZone()
    self.extensionCatalog = extensionCatalog
    self.workspaceFolder = workspaceFolder
    self.windowUsage = windowUsage
    self.harness = harness
    var onFault: ((String) -> Void)?
    store = JobStore.open(folder: folder, now: now()) { onFault?($0) }
    onFault = { [weak self] in self?.abandon($0) }
    store.onRunsRemoved = { [weak self] in self?.scheduleConversationCleanup() }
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
    _ change: (inout ActiveJobRuns, inout JobStateChanges) throws -> T,
    then body: () -> Void = {}
  ) throws -> T {
    try prepareForOperation(at: currentTime())
    var next = runs
    var changes = JobStateChanges()
    let result = try change(&next, &changes)
    let started = try startAndSave(next, adding: changes)
    for planned in changes.plannedRuns.values {
      nextEvaluation = min(nextEvaluation, planned.startsAt)
    }
    body()
    follow(started)
    return result
  }

  func prepareForOperation(at time: Date) throws {
    try requireReady()
    if isUnsaved || runs.nextWaitDeadline.map({ $0 <= time }) == true { try advanceOrThrow() }
    if startsWork { try launchDue(at: time) }
  }

  func advanceOrThrow() throws {
    follow(try startAndSave(runs, adding: JobStateChanges()))
  }

  func advance(
    recording attempts: [StepAttemptEvent] = [], checks: [WatchCheckEvent] = [],
    worktrees changed: [UUID: JobWorktree?] = [:],
    _ change: (inout ActiveJobRuns) -> Void = { _ in }
  ) {
    guard phase == .ready else { return }
    var next = runs
    change(&next)
    let changes = JobStateChanges(attempts: attempts, checks: checks, worktrees: changed)
    do { follow(try startAndSave(next, adding: changes)) } catch {
      guard phase == .ready else { return }
      Log.jobs.warning(
        """
        failed to save runs, retrying: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      runs = next
      unsaved = changes.adding(earlier: unsaved)
      apply(changed)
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
    if startsWork {
      let capacities = Dictionary(
        uniqueKeysWithValues: try store.resources().map { ($0.name, $0.capacity) })
      started = next.startReady(capacities: capacities, now: now())
    }
    for step in started { decideFolder(of: step.run, in: &next) }
    changes.attempts += started.filter { next.recordsAttempts(of: $0) }.map(StepAttemptEvent.began)
    try save(next, adding: changes)
    return started
  }

  func record(_ changes: JobStateChanges, then body: () -> Void = {}) throws {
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
    changes = changes.adding(earlier: unsaved)
    if changes != JobStateChanges() { try store.save(changes, now: now()) }
    for run in changes.runs {
      savedRuns[run.id] = run.isEnded ? nil : run
      noteTimes(of: run)
    }
    let problems = apply(changes.triggers)
    apply(changes.worktrees)
    runs = next
    unsaved = JobStateChanges()
    isUnsaved = false
    hasRunsToStart = hasRunsToStart || hasAccepted
    cancelSaveRetry?()
    cancelSaveRetry = nil
    followUps += takeBegunWaits().map { wait in { [weak self] in self?.onWaitBegan?(wait) } }
    let notices = ended.compactMap(JobNotice.init(ended:)) + problems
    followUps += notices.map { notice in { [weak self] in self?.onNotice?(notice) } }
    if !ended.isEmpty { releaseConversations(usedBy: ended) }
  }

  private func noteTimes(of run: JobRun) {
    let (id, time) = (run.id, currentTime())
    switch run.status {
    case .running, .waitingInput:
      runningSince[id] = runningSince[id] ?? time
      heldSince[id] = nil
    case .held:
      heldSince[id] = heldSince[id] ?? time
    case .planned, .queued, .succeeded, .failed, .skipped, .cancelled:
      runningSince[id] = nil
      heldSince[id] = nil
    }
  }

  func releaseConversations(usedBy endedRuns: [JobRun]) {
    let released = conversationsToRelease.intersection(endedRuns.flatMap(\.conversations))
    conversationsToRelease.subtract(released)
    followUps.append { [weak self] in self?.onConversationsReleased?(released) }
  }

  private func apply(_ changed: [UUID: JobWorktree?]) {
    for (run, worktree) in changed {
      worktrees[run] = worktree.flatMap { $0.state.isSettled ? nil : $0 }
    }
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
    followUps.append { [weak self] in self?.beginStepsWithWorktree() }
    guard !isFollowingUp else { return }
    isFollowingUp = true
    while !followUps.isEmpty { followUps.removeFirst()() }
    isFollowingUp = false
    syncWatching()
    armTimer()
    reclaimWorktrees()
    notifyIfIdle()
    wakeRunWaiters()
    onJobsChanged?()
  }

  func armTimer() {
    timer?.cancel()
    timer = nil
    guard phase == .ready, !isUnsaved, startsWork else { return }
    let time = currentTime()
    let launch = cancelLaunchRetry == nil ? nextLaunch(after: time) : nil
    guard let deadline = [runs.nextWaitDeadline, launch].compactMap(\.self).min() else { return }
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.setEventHandler { [weak self] in
      MainActor.assumeIsolated { self?.tick() }
    }
    timer.schedule(wallDeadline: .now() + max(0, deadline.timeIntervalSince(now())))
    timer.resume()
    self.timer = timer
  }

  var isIdle: Bool {
    commands.isEmpty && conversations.isEmpty && checks.isEmpty && creations.isEmpty
  }

  func notifyIfIdle() {
    guard isIdle else { return }
    let waiters = idleWaiters
    idleWaiters = []
    for body in waiters { body() }
  }

  func abandon(_ reason: String) {
    discardRuns(reason)
    for step in [StepAddress](commands.keys) + conversations.map(\.address) { stop(step) }
    for check in checks.values { stop(check) }
    for run in creations.keys { stopCreatingWorktree(of: run) }
    onConversationsReleased?([])
    onJobsChanged?()
  }

  func discardRuns(_ reason: String) {
    phase = .unavailable(reason)
    runs = ActiveJobRuns()
    savedRuns = [:]
    runningSince = [:]
    heldSince = [:]
    conversationsToRelease = []
    unsaved = JobStateChanges()
    worktrees = [:]
    armTimer()
    cancelSaveRetry?()
    cancelSaveRetry = nil
    cancelLaunchRetry?()
    cancelLaunchRetry = nil
    cancelReclaimRetry?()
    cancelReclaimRetry = nil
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

  func settle(
    _ settled: Phase, restored: [JobRun] = [], worktrees unsettled: [UUID: JobWorktree] = [:]
  ) {
    phase = settled
    worktrees = unsettled
    savedRuns = Dictionary(uniqueKeysWithValues: restored.map { ($0.id, $0) })
    let time = currentTime()
    runningSince = savedRuns.filter { $0.value.stage == .begun }.mapValues { _ in time }
    heldSince = savedRuns.filter { $0.value.status == .held }.mapValues { _ in time }
    runs = ActiveJobRuns(restored)
    conversationsToRelease = Set(restored.flatMap(\.conversations))
  }
}
