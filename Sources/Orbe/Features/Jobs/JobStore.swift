import Foundation
import OrbeJobCore
import os

@MainActor
final class JobStore {
  private enum State {
    case opening(DispatchWorkItem, OpenedDatabase)
    case open(JobDatabase)
    case unavailable(String)
  }

  private final class OpenedDatabase: @unchecked Sendable {
    var state: State?
  }

  nonisolated(unsafe) static var folderOverride: URL?

  nonisolated static var folder: URL? {
    folderOverride ?? StateDir.base()?.appendingPathComponent("jobs", isDirectory: true)
  }

  private var state: State
  private let onFault: ((String) -> Void)?
  var onRunsRemoved: (() -> Void)?
  private var waiters: [@MainActor () -> Void] = []
  private var removedWorkspaces: [(id: UUID, at: Date)] = []

  private init(state: State, onFault: ((String) -> Void)?) {
    self.state = state
    self.onFault = onFault
  }

  static func open(
    folder: URL? = nil, now: Date, onFault: ((String) -> Void)? = nil
  ) -> JobStore {
    guard let folder = folder ?? Self.folder else {
      return JobStore(
        state: .unavailable("the job database is unavailable: the state folder is unknown"),
        onFault: onFault)
    }
    let opened = OpenedDatabase()
    let work = DispatchWorkItem { opened.state = openDatabase(folder: folder, now: now) }
    let store = JobStore(state: .opening(work, opened), onFault: onFault)
    work.notify(queue: .main) {
      MainActor.assumeIsolated {
        store.finishOpening()
        store.notifyWaiters()
      }
    }
    DispatchQueue.global(qos: .default).async(execute: work)
    return store
  }

  private nonisolated static func openDatabase(folder: URL, now: Date) -> State {
    switch StateDatabase.open(
      folder: folder, version: JobDatabase.version, schema: JobDatabase.schema,
      migrations: JobDatabase.migrations,
      read: { try JobDatabase.recordHistoryStart(in: $0, now: now) })
    {
    case .refused(let reason):
      return .unavailable("the job database is unavailable: the database \(reason)")
    case .opened(let opened):
      let folders = JobRunFolders(base: folder.appendingPathComponent("runs", isDirectory: true))
      let database = JobDatabase(db: opened.database, folders: folders)
      do {
        try opened.database.exec("PRAGMA synchronous = FULL")
        let used = try database.transaction {
          _ = try database.pruneRuns(now: now)
          return try database.folderIDs()
        }
        folders.remove(folders.leftovers(keeping: used))
      } catch let error as SQLiteError where error.isBroken {
        return .unavailable(broken(error))
      } catch {
        Log.jobs.warning(
          """
          failed to delete old runs: \(Log.errorSummary(error), privacy: .public) \
          (\(String(describing: error), privacy: .private))
          """)
      }
      return .open(database)
    }
  }

  private nonisolated static func broken(_ error: SQLiteError) -> String {
    let reason = "the job database is broken: \(error)"
    Log.jobs.error(
      """
      job database broken: \(Log.errorSummary(error), privacy: .public) \
      (\(String(describing: error), privacy: .private))
      """)
    return reason
  }

  private func finishOpening() {
    guard case .opening(_, let opened) = state, let result = opened.state else { return }
    opened.state = nil
    state = result
    let removed = removedWorkspaces
    removedWorkspaces = []
    for workspace in removed {
      do { try deleteJobs(in: workspace.id, now: workspace.at) } catch {
        Log.jobs.error(
          """
          failed to delete jobs of workspace \(workspace.id.uuidString, privacy: .public): \
          \(Log.errorSummary(error), privacy: .public) \
          (\(String(describing: error), privacy: .private))
          """)
      }
    }
  }

  private func notifyWaiters() {
    let ready = waiters
    waiters = []
    for body in ready { body() }
  }

  func whenSettled(_ body: @escaping @MainActor () -> Void) {
    if isOpening { waiters.append(body) } else { body() }
  }

  var isAvailable: Bool { unavailableReason == nil }

  var unavailableReason: String? {
    switch state {
    case .opening: "the job database is still being opened"
    case .open: nil
    case .unavailable(let reason): reason
    }
  }

  private var isOpening: Bool {
    if case .opening = state { true } else { false }
  }

  func close() {
    if case .opening(let work, _) = state, !removedWorkspaces.isEmpty {
      work.wait()
      finishOpening()
    }
    if isOpening || isAvailable { state = .unavailable("the job database is closed") }
    notifyWaiters()
  }

  private func requireDatabase() throws -> JobDatabase {
    if case .open(let database) = state { return database }
    throw JobStoreError.unavailable(unavailableReason ?? "")
  }

  func perform<T>(_ body: (JobDatabase) throws -> T) throws -> T {
    let database = try requireDatabase()
    do { return try database.transaction { try body(database) } } catch {
      if let error = error as? JobStoreError { throw error }
      guard let error = error as? SQLiteError else {
        throw JobStoreError.failed("\(error)")
      }
      guard error.isBroken else { throw JobStoreError.sqlite(error) }
      let reason = Self.broken(error)
      state = .unavailable(reason)
      onFault?(reason)
      throw JobStoreError.unavailable(reason)
    }
  }

  func performRemovingRuns<T>(
    endedChecks: [UUID] = [], _ body: (JobDatabase) throws -> (result: T, removed: [UUID])
  ) throws -> T {
    let folders = try requireDatabase().folders
    let (result, removed) = try perform(body)
    folders.remove(removed + endedChecks)
    if !removed.isEmpty { onRunsRemoved?() }
    return result
  }

  func artifacts(of run: UUID) throws -> URL { try requireDatabase().folders.artifacts(of: run) }

  func groupRecords(of run: UUID) throws -> @Sendable (pid_t) -> ProcessGroupRecord {
    let folders = try requireDatabase().folders
    return { folders.groupRecord($0, of: run) }
  }

  func newOutputFile(of run: UUID) throws -> URL {
    try requireDatabase().folders.newOutputFile(of: run)
  }
}

extension JobStore {
  func calendars() throws -> [StoredCalendar] { try perform { try $0.calendars() } }

  func setCalendar(
    _ definition: JobCalendarDefinition, basedOn version: Int?, now: Date
  ) throws -> Int {
    try perform { try $0.setCalendar(definition, basedOn: version, now: now) }
  }

  func deleteCalendar(_ id: String) throws -> Bool { try perform { try $0.deleteCalendar(id) } }

  func resources() throws -> [StoredResource] { try perform { try $0.resources() } }

  func setResource(_ name: String, capacity: Int, basedOn version: Int?) throws -> Int {
    try perform { try $0.setResource(name, capacity: capacity, basedOn: version) }
  }

  func deleteResource(_ name: String) throws -> Bool { try perform { try $0.deleteResource(name) } }

  func jobs() throws -> [StoredJob] { try perform { try $0.jobs() } }

  func jobStates() throws -> [StoredJobState] { try perform { try $0.jobStates() } }

  func lastRunEnds() throws -> [JobKey: Date] { try perform { try $0.lastRunEnds() } }

  func jobCount(in workspace: UUID) throws -> Int {
    try perform { try $0.jobCount(in: workspace) }
  }

  func job(_ key: JobKey) throws -> StoredJob? { try perform { try $0.job(key) } }

  func setJob(
    _ definition: JobDefinition, in workspace: UUID, basedOn version: Int?, now: Date
  ) throws -> Int {
    try perform { try $0.setJob(definition, in: workspace, basedOn: version, now: now) }
  }

  func add(
    calendars: [JobCalendarDefinition], resources: [JobResource], jobs: [JobBundle.Job],
    to workspace: UUID, now: Date
  ) throws -> BundleVersions {
    try perform { database in
      var versions = BundleVersions()
      for calendar in calendars {
        versions.calendars[calendar.id] = try database.setCalendar(
          calendar, basedOn: nil, now: now)
      }
      for resource in resources {
        versions.resources[resource.name] = try database.setResource(
          resource.name, capacity: resource.capacity, basedOn: nil)
      }
      for job in jobs {
        let id = job.definition.id
        versions.jobs[id] = try database.setJob(
          job.definition, in: workspace, basedOn: nil, now: now)
        if !job.isEnabled {
          try database.setEnabled(false, JobKey(workspace: workspace, id: id), now: now)
        }
      }
      return versions
    }
  }

  func setEnabled(_ isEnabled: Bool, _ job: JobKey, now: Date) throws {
    try perform { try $0.setEnabled(isEnabled, job, now: now) }
  }

  func deleteJob(_ job: JobKey, now: Date) throws -> Bool {
    try performRemovingRuns { database in
      (try database.deleteJob(job), try database.pruneRuns(now: now))
    }
  }

  func deleteJobs(in workspace: UUID, now: Date) throws {
    if isOpening { return removedWorkspaces.append((workspace, now)) }
    try performRemovingRuns { database in
      (try database.deleteJobs(in: workspace), try database.pruneRuns(now: now))
    }
  }

  func evaluations(of job: JobKey) throws -> [String: Date] {
    try perform { try $0.evaluations(of: job) }
  }

  func eventStates(of job: JobKey) throws -> [String: EventTriggerState] {
    try perform { try $0.eventStates(of: job) }
  }

  func plannedRuns(of job: JobKey) throws -> [PlannedRunKey: PlannedRun] {
    try perform { try $0.plannedRuns(of: job) }
  }
}
