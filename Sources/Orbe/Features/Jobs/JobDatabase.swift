import Foundation
import OrbeJobCore

struct JobDatabase {
  let db: SQLiteDatabase
  let folders: JobRunFolders

  func transaction<T>(_ body: () throws -> T) throws -> T { try db.transaction(body) }

  private func nextVersion(after current: Int?, basedOn base: Int?) throws -> Int {
    guard base == current else { throw JobStoreError.versionMismatch(current: current) }
    return try db.select(
      """
      INSERT INTO last_version (id, version) VALUES (1, 1)
      ON CONFLICT (id) DO UPDATE SET version = version + 1 RETURNING version
      """, []
    ) { $0.int(at: 0) }[0]
  }

  static func text(_ json: Data) -> String {
    guard let text = String(bytes: json, encoding: .utf8) else {
      preconditionFailure("UTF-8 でない JSON は無い")
    }
    return text
  }

  static func json(_ value: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return text(try encoder.encode(value))
  }
}

extension SQLiteStatement {
  func requiredText(at column: Int) throws -> String {
    try required(text(at: column), at: column)
  }

  func requiredUUID(at column: Int) throws -> UUID {
    try required(uuid(at: column), at: column)
  }

  func required<T>(_ value: T?, at column: Int) throws -> T {
    guard let value else { throw JobStoreError.failed("unexpected value in column \(column)") }
    return value
  }
}

extension JobDatabase {
  func calendars() throws -> [StoredCalendar] {
    try db.select("SELECT id, version, definition_json FROM calendars ORDER BY id", []) { row in
      let json = try row.requiredText(at: 2)
      return StoredCalendar(
        id: try row.requiredText(at: 0), version: row.int(at: 1), json: json,
        definition: Result { () throws(JobDefinitionError) in
          try JobCalendarDefinition(json: Data(json.utf8))
        }.mapError(UnreadableContent.init))
    }
  }

  func setCalendar(
    _ definition: JobCalendarDefinition, basedOn base: Int?, now: Date
  ) throws -> Int {
    let current = try db.select(
      "SELECT version FROM calendars WHERE id = ?1", [.text(definition.id)]
    ) { $0.int(at: 0) }.first
    let version = try nextVersion(after: current, basedOn: base)
    try db.run(
      """
      INSERT INTO calendars (id, version, definition_json) VALUES (?1, ?2, ?3)
      ON CONFLICT (id) DO UPDATE SET
        version = excluded.version, definition_json = excluded.definition_json
      """, [.text(definition.id), .integer(Int64(version)), .text(Self.text(definition.json))])
    for job in try jobs() {
      for id in try schedules(of: job, using: definition.id) {
        try advance(TriggerAddress(job: job.key, trigger: id), to: now)
      }
    }
    return version
  }

  private func schedules(of job: StoredJob, using calendar: String) throws -> [String] {
    switch job.definition {
    case .success(let definition):
      definition.triggers.filter {
        if case .schedule(let schedule) = $0.source { schedule.calendar == calendar } else { false }
      }.map(\.id)
    case .failure:
      try triggerKinds(of: job.key).filter { $0.value == TriggerKind.schedule.rawValue }.map(\.key)
    }
  }

  func deleteCalendar(_ id: String) throws -> Bool {
    try !db.select("DELETE FROM calendars WHERE id = ?1 RETURNING id", [.text(id)]) { _ in }.isEmpty
  }

  func resources() throws -> [StoredResource] {
    try db.select("SELECT name, version, capacity FROM resources ORDER BY name", []) { row in
      StoredResource(
        name: try row.requiredText(at: 0), version: row.int(at: 1), capacity: row.int(at: 2))
    }
  }

  func setResource(_ name: String, capacity: Int, basedOn base: Int?) throws -> Int {
    let current = try db.select(
      "SELECT version FROM resources WHERE name = ?1", [.text(name)]
    ) { $0.int(at: 0) }.first
    let version = try nextVersion(after: current, basedOn: base)
    try db.run(
      """
      INSERT INTO resources (name, version, capacity) VALUES (?1, ?2, ?3)
      ON CONFLICT (name) DO UPDATE SET version = excluded.version, capacity = excluded.capacity
      """, [.text(name), .integer(Int64(version)), .integer(Int64(capacity))])
    return version
  }

  func deleteResource(_ name: String) throws -> Bool {
    try !db.select("DELETE FROM resources WHERE name = ?1 RETURNING name", [.text(name)]) { _ in }
      .isEmpty
  }
}

extension JobDatabase {
  static let jobNumber = "(SELECT number FROM jobs WHERE workspace_id = ?1 AND id = ?2)"

  static func values(_ job: JobKey) -> [SQLiteValue] {
    [.uuid(job.workspace), .text(job.id)]
  }

  func jobs() throws -> [StoredJob] {
    try jobs("ORDER BY workspace_id, id", [])
  }

  func job(_ key: JobKey) throws -> StoredJob? {
    try jobs("WHERE workspace_id = ?1 AND id = ?2", Self.values(key)).first
  }

  func jobCount(in workspace: UUID) throws -> Int {
    try db.select("SELECT count(*) FROM jobs WHERE workspace_id = ?1", [.uuid(workspace)]) {
      $0.int(at: 0)
    }[0]
  }

  private func jobs(_ clause: String, _ values: [SQLiteValue]) throws -> [StoredJob] {
    try db.select(
      "SELECT workspace_id, id, version, enabled, definition_json FROM jobs \(clause)", values
    ) { row in
      let json = try row.requiredText(at: 4)
      return StoredJob(
        key: JobKey(workspace: try row.requiredUUID(at: 0), id: try row.requiredText(at: 1)),
        version: row.int(at: 2), isEnabled: row.int(at: 3) == 1, json: json,
        definition: JobDefinition.read(json))
    }
  }

  func setJob(
    _ definition: JobDefinition, in workspace: UUID, basedOn base: Int?, now: Date
  ) throws -> Int {
    let key = JobKey(workspace: workspace, id: definition.id)
    let current = try job(key)
    let version = try nextVersion(after: current?.version, basedOn: base)
    try db.run(
      """
      INSERT INTO jobs (workspace_id, id, version, enabled, definition_json)
      VALUES (?1, ?2, ?3, 1, ?4)
      ON CONFLICT (workspace_id, id) DO UPDATE SET
        version = excluded.version, definition_json = excluded.definition_json
      """, Self.values(key) + [.integer(Int64(version)), .text(Self.text(definition.json))])
    let previous = (try? current?.definition.get())?.triggers ?? []
    try replaceTriggers(of: key, previous, with: definition.triggers, now: now)
    return version
  }

  func setEnabled(_ isEnabled: Bool, _ job: JobKey, now: Date) throws {
    guard let current = try self.job(job) else { throw JobStoreError.notFound }
    if current.isEnabled != isEnabled {
      try db.run(
        "UPDATE jobs SET enabled = ?3 WHERE workspace_id = ?1 AND id = ?2",
        Self.values(job) + [.bool(isEnabled)])
    }
    guard isEnabled else { return }
    let restarted =
      current.isEnabled
      ? try eventStates(of: job).filter { $0.value.stop != nil }.map(\.key)
      : Array(try triggerKinds(of: job).keys)
    for id in restarted {
      let trigger = TriggerAddress(job: job, trigger: id)
      try advance(trigger, to: now)
      try restart(trigger, keepsCheck: false)
    }
  }

  func deleteJob(_ job: JobKey) throws -> Bool {
    try !db.select(
      "DELETE FROM jobs WHERE workspace_id = ?1 AND id = ?2 RETURNING id", Self.values(job)
    ) { _ in }.isEmpty
  }

  func deleteJobs(in workspace: UUID) throws {
    try db.run("DELETE FROM jobs WHERE workspace_id = ?1", [.uuid(workspace)])
  }

  func evaluations(of job: JobKey) throws -> [String: Date] {
    Dictionary(
      uniqueKeysWithValues: try db.select(
        "SELECT id, evaluated_at FROM triggers WHERE job_number = \(Self.jobNumber)",
        Self.values(job)
      ) { (try $0.requiredText(at: 0), $0.date(at: 1)) })
  }

  func advance(_ trigger: TriggerAddress, to date: Date) throws {
    let values = Self.values(trigger.job) + [.text(trigger.trigger), .date(date)]
    try db.run(
      """
      UPDATE triggers SET evaluated_at = max(evaluated_at, ?4)
      WHERE job_number = \(Self.jobNumber) AND id = ?3
      """, values)
    try db.run(
      """
      DELETE FROM planned_run_changes
      WHERE job_number = \(Self.jobNumber) AND trigger_id = ?3 AND status <> 'held'
        AND max(scheduled_at, coalesce(moved_to, scheduled_at)) <= ?4
      """, values)
  }

  func plannedRuns(of job: JobKey) throws -> [PlannedRunKey: PlannedRun] {
    Dictionary(
      uniqueKeysWithValues: try db.select(
        """
        SELECT trigger_id, scheduled_at, status, moved_to FROM planned_run_changes
        WHERE job_number = \(Self.jobNumber)
        """, Self.values(job)
      ) { row in
        let status = PlannedRun.Status(rawValue: try row.requiredText(at: 2))
        let planned = PlannedRun(
          scheduledAt: row.date(at: 1), status: try row.required(status, at: 2),
          movedTo: row.optionalDate(at: 3))
        let trigger = TriggerAddress(job: job, trigger: try row.requiredText(at: 0))
        return (PlannedRunKey(trigger: trigger, scheduledAt: planned.scheduledAt), planned)
      })
  }

  func setPlannedRun(_ key: PlannedRunKey, _ planned: PlannedRun) throws {
    let place =
      Self.values(key.trigger.job) + [.text(key.trigger.trigger), .date(key.scheduledAt)]
    guard planned.isChanged else {
      try db.run(
        """
        DELETE FROM planned_run_changes
        WHERE job_number = \(Self.jobNumber) AND trigger_id = ?3 AND scheduled_at = ?4
        """, place)
      return
    }
    try db.run(
      """
      INSERT INTO planned_run_changes (job_number, trigger_id, scheduled_at, status, moved_to)
      SELECT job_number, id, ?4, ?5, ?6 FROM triggers
      WHERE job_number = \(Self.jobNumber) AND id = ?3
      ON CONFLICT (job_number, trigger_id, scheduled_at) DO UPDATE SET
        status = excluded.status, moved_to = excluded.moved_to
      """, place + [.text(planned.status.rawValue), .optional(planned.movedTo)])
  }
}

extension JobDefinition {
  static func read(_ json: String) -> Result<JobDefinition, UnreadableContent> {
    Result { () throws(JobDefinitionError) in try JobDefinition(json: Data(json.utf8)) }
      .mapError(UnreadableContent.init)
  }
}

extension UnreadableContent {
  init(_ error: JobDefinitionError) { self.init(reason: error.message) }
}
