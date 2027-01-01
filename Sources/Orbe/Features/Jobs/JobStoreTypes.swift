import Foundation
import OrbeJobCore

enum JobStoreError: LogPublicError, Equatable {
  case unavailable(String)
  case versionMismatch(current: Int?)
  case notFound
  case invalidColumnValue(Int)
  case failed(String)
  case sqlite(SQLiteError)

  var logPublicSummary: String {
    switch self {
    case .unavailable: "unavailable"
    case .versionMismatch(let current?): "versionMismatch(\(current))"
    case .versionMismatch(nil): "versionMismatch(missing)"
    case .notFound: "notFound"
    case .invalidColumnValue(let column): "invalidColumnValue(\(column))"
    case .failed: "failed"
    case .sqlite(let error): error.logPublicSummary
    }
  }
}

extension JobStoreError: CustomStringConvertible {
  var description: String {
    switch self {
    case .unavailable(let reason), .failed(let reason): reason
    case .versionMismatch(let current?): "the current version is \(current)"
    case .versionMismatch(nil): "it does not exist"
    case .notFound: "not found"
    case .invalidColumnValue(let column): "unexpected value in column \(column)"
    case .sqlite(let error): error.description
    }
  }
}

struct UnreadableContent: Error, Equatable, CustomStringConvertible {
  let reason: String

  var description: String { reason }
}

struct StoredCalendar: Equatable {
  let id: String
  let version: Int
  let json: String
  let definition: Result<JobCalendarDefinition, UnreadableContent>
}

struct StoredResource: Equatable {
  let name: String
  let version: Int
  let capacity: Int
}

struct StoredJob: Equatable {
  let key: JobKey
  let version: Int
  let isEnabled: Bool
  let json: String
  let definition: Result<JobDefinition, UnreadableContent>
}

struct BundleVersions: Equatable {
  var calendars: [String: Int] = [:]
  var resources: [String: Int] = [:]
  var jobs: [String: Int] = [:]
}

struct StoredRun: Equatable {
  let id: UUID
  let status: JobRunStatus
  let run: Result<JobRun, UnreadableContent>
}

struct UnfinishedRuns: Equatable {
  let readable: [JobRun]
  let unreadable: [UUID: String]
}

struct TriggerAddress: Hashable, Sendable {
  let job: JobKey
  let trigger: String
}

struct PlannedRunKey: Hashable, Sendable {
  let trigger: TriggerAddress
  let scheduledAt: Date
}

struct StepAttemptEnd: Equatable, Sendable {
  let succeeded: Bool
  var reason: String?
  var exitCode: Int?
  var output: StepOutput?
  var errorOutput: StepOutput?
  var json: JSONValue?
}

struct OpenStepAttempt: Equatable {
  let step: StepAddress
  var conversation: UUID?
  var processGroups: [pid_t] = []
}

enum StepAttemptEvent: Equatable, Sendable {
  case began(StepAddress)
  case assigned(StepAddress, conversation: UUID)
  case launched(StepAddress, group: pid_t)
  case ended(StepAddress, StepAttemptEnd)
}

enum WatchCheckEvent: Equatable, Sendable {
  case launched(UUID, group: pid_t)
  case ended(UUID)

  var endedCheck: UUID? {
    if case .ended(let check) = self { check } else { nil }
  }
}

struct OpenWatchCheck: Equatable {
  let id: UUID
  let processGroup: pid_t
}

struct JobStateChanges: Equatable, Sendable {
  var runs: [JobRun] = []
  var attempts: [StepAttemptEvent] = []
  var plannedRuns: [PlannedRunKey: PlannedRun] = [:]
  var evaluations: [TriggerAddress: Date] = [:]
  var triggers: [TriggerAddress: EventTriggerState] = [:]
  var checks: [WatchCheckEvent] = []
  var worktrees: [UUID: JobWorktree?] = [:]
  var unreadableRuns: [UUID: String] = [:]

  func adding(earlier: JobStateChanges) -> JobStateChanges {
    var changes = self
    changes.attempts = earlier.attempts + attempts
    changes.checks = earlier.checks + checks
    changes.worktrees = earlier.worktrees.merging(worktrees) { $1 }
    changes.unreadableRuns = earlier.unreadableRuns.merging(unreadableRuns) { $1 }
    return changes
  }
}
