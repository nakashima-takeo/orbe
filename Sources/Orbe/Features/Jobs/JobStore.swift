import Foundation
import OrbeJobCore

/// ジョブ DB（`jobs/db.sqlite`）と成果物のフォルダ（`jobs/runs/`）の唯一の窓口。
/// 起動時の検査は DB の全体を読むので、裏で開く。ウィンドウを出すのに、ジョブ DB は要らない。
@MainActor
final class JobStore {
  private enum State {
    case opening(DispatchWorkItem, OpenedDatabase)
    case open(JobDatabase)
    case unavailable(String)
  }

  /// 裏で開いた結果。`DispatchWorkItem` が終わってから取り出す。
  private final class OpenedDatabase: @unchecked Sendable {
    var state: State?
  }

  /// テスト専用 seam。`TestIsolation.beginCase()` が `caseDir/jobs` へ無条件設定する。
  nonisolated(unsafe) static var folderOverride: URL?

  nonisolated static var folder: URL? {
    folderOverride ?? StateDir.base()?.appendingPathComponent("jobs", isDirectory: true)
  }

  private var state: State
  /// 運転中に DB の破損を見つけたときに、1 回だけ呼ぶ。
  private let onFault: ((String) -> Void)?
  /// 履歴から実行が消えるたびに呼ぶ。
  var onRunsRemoved: (() -> Void)?
  private var waiters: [@MainActor () -> Void] = []
  /// 開き終わるまでに削除された workspace と、その時刻。
  private var removedWorkspaces: [(id: UUID, at: Date)] = []

  private init(state: State, onFault: ((String) -> Void)?) {
    self.state = state
    self.onFault = onFault
  }

  /// すぐに返り、裏で開く。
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
    // `.utility` ではディスクの読み込みが後回しにされ、ジョブを使えるまでの時間が大きく延びる。
    DispatchQueue.global(qos: .default).async(execute: work)
    return store
  }

  /// 履歴の回収と、消し残したフォルダを探すことまで行う。フォルダを探すのは、新しい実行のフォルダができる前に済ませる。
  private nonisolated static func openDatabase(folder: URL, now: Date) -> State {
    switch StateDatabase.open(
      folder: folder, version: JobDatabase.version, schema: JobDatabase.schema,
      read: { try JobDatabase.recordHistoryStart(in: $0, now: now) })
    {
    case .refused(let reason):
      return .unavailable("the job database is unavailable: the database \(reason)")
    case .opened(let opened):
      let folders = JobRunFolders(base: folder.appendingPathComponent("runs", isDirectory: true))
      let database = JobDatabase(db: opened.database, folders: folders)
      do {
        // ほかの DB が使う `NORMAL` では、確定した保存が macOS の異常終了で巻き戻りうる。ジョブでは、起動した記録だけが失われ、やり直しの
        // 効かないコマンドがもう一度動くので、確定のたびに書き出しを待つ。
        try opened.database.exec("PRAGMA synchronous = FULL")
        let used = try database.transaction {
          _ = try database.pruneRuns(now: now)
          return try database.folderIDs()
        }
        folders.remove(folders.leftovers(keeping: used))
      } catch let error as SQLiteError where error.isBroken {
        return .unavailable(broken(error))
      } catch {
        NSLog("%@", "[jobs] failed to delete old runs: \(error)")
      }
      return .open(database)
    }
  }

  private nonisolated static func broken(_ error: SQLiteError) -> String {
    let reason = "the job database is broken: \(error)"
    NSLog("%@", "[jobs] \(reason)")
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
        NSLog("%@", "[jobs] failed to delete jobs of workspace \(workspace.id): \(error)")
      }
    }
  }

  private func notifyWaiters() {
    let ready = waiters
    waiters = []
    for body in ready { body() }
  }

  /// 使えるか使えないかが決まったら呼ぶ。決まっていれば、その場で呼ぶ。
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

  /// 開いている途中で閉じるときは、workspace の削除が残っているときだけ、開き終わるのを待って消す。待たないと、workspace の無い
  /// ジョブが残り続ける。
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

  /// 読み書きを 1 つのトランザクションで行う。DB の破損を見つけたら接続を手放し、退避は次の起動の検査に任せる。
  func perform<T>(_ body: (JobDatabase) throws -> T) throws -> T {
    let database = try requireDatabase()
    do { return try database.transaction { try body(database) } } catch {
      if let error = error as? JobStoreError { throw error }
      guard let error = error as? SQLiteError, error.isBroken else {
        throw JobStoreError.failed("\(error)")
      }
      let reason = Self.broken(error)
      state = .unavailable(reason)
      onFault?(reason)
      throw JobStoreError.unavailable(reason)
    }
  }

  /// `body` が返した実行と、`endedChecks` の監視コマンドの確認について、成果物を、確定した後に消す。先に消すと、確定に失敗したときに、
  /// 履歴だけが残る。
  func performRemovingRuns<T>(
    endedChecks: [UUID] = [], _ body: (JobDatabase) throws -> (result: T, removed: [UUID])
  ) throws -> T {
    let folders = try requireDatabase().folders
    let (result, removed) = try perform(body)
    folders.remove(removed + endedChecks)
    if !removed.isEmpty { onRunsRemoved?() }
    return result
  }

  /// 実行か、監視コマンドの 1 回の確認の、成果物のフォルダ。作るのは、使う側。
  func artifacts(of run: UUID) throws -> URL { try requireDatabase().folders.artifacts(of: run) }

  /// `run` のコマンドのプロセスグループの、番号ごとの記録。
  func groupRecords(of run: UUID) throws -> @Sendable (pid_t) -> ProcessGroupRecord {
    let folders = try requireDatabase().folders
    return { folders.groupRecord($0, of: run) }
  }

  /// コマンドが JSON の結果を書くファイル。呼ぶたびに、違う名前になる。
  func newOutputFile(of run: UUID) throws -> URL {
    try requireDatabase().folders.newOutputFile(of: run)
  }
}

/// 書き換えは、`basedOn` が今の版と同じときだけ受け付け、新しい版を返す。`basedOn` が nil なら、新しく作る。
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

  func jobCount(in workspace: UUID) throws -> Int {
    try perform { try $0.jobCount(in: workspace) }
  }

  func job(_ key: JobKey) throws -> StoredJob? { try perform { try $0.job(key) } }

  func setJob(
    _ definition: JobDefinition, in workspace: UUID, basedOn version: Int?, now: Date
  ) throws -> Int {
    try perform { try $0.setJob(definition, in: workspace, basedOn: version, now: now) }
  }

  /// まとめて新しく作る。1 つでも作れなければ、何も変えない。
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

  /// 終わっていない実行は残り、終わったときに消える。
  func deleteJob(_ job: JobKey, now: Date) throws -> Bool {
    try performRemovingRuns { database in
      (try database.deleteJob(job), try database.pruneRuns(now: now))
    }
  }

  /// 開いている途中なら、開き終わった直後に消す。
  func deleteJobs(in workspace: UUID, now: Date) throws {
    if isOpening { return removedWorkspaces.append((workspace, now)) }
    try performRemovingRuns { database in
      (try database.deleteJobs(in: workspace), try database.pruneRuns(now: now))
    }
  }

  /// きっかけの ID ごとの、評価を終えた時刻。
  func evaluations(of job: JobKey) throws -> [String: Date] {
    try perform { try $0.evaluations(of: job) }
  }

  /// きっかけの ID ごとの、できごとの状態。
  func eventStates(of job: JobKey) throws -> [String: EventTriggerState] {
    try perform { try $0.eventStates(of: job) }
  }

  /// 計算で求めた予定から変わっている回だけを返す。
  func plannedRuns(of job: JobKey) throws -> [PlannedRunKey: PlannedRun] {
    try perform { try $0.plannedRuns(of: job) }
  }
}
