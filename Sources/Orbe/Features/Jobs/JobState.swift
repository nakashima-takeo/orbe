import Foundation
import OrbeJobCore

enum JobState: Equatable {
  case waiting(ConversationWait)
  case problem(EventTriggerState.Problem, since: Date)
  case running(since: Date)
  case disabled
  case failed(at: Date)
  case idle

  init(
    isEnabled: Bool, wait: ConversationWait?, problems: [EventTriggerState.DatedProblem],
    runningSince: Date?, failedAt: Date?
  ) {
    let problem = problems.min { ($0.problem.order, $0.since) < ($1.problem.order, $1.since) }
    if let wait {
      self = .waiting(wait)
    } else if let problem {
      self = .problem(problem.problem, since: problem.since)
    } else if let runningSince {
      self = .running(since: runningSince)
    } else if !isEnabled {
      self = .disabled
    } else if let failedAt {
      self = .failed(at: failedAt)
    } else {
      self = .idle
    }
  }
}

extension EventTriggerState.Problem {
  fileprivate var order: Int {
    switch self {
    case .stopped: 0
    case .check: 1
    case .condition: 2
    }
  }
}

enum JobSummary: Int, Comparable {
  case failed, running, idle, disabled

  init?(_ states: [JobState]) {
    guard let summary = states.map(JobSummary.init).min() else { return nil }
    self = summary
  }

  private init(_ state: JobState) {
    switch state {
    case .problem, .failed: self = .failed
    case .waiting, .running: self = .running
    case .idle: self = .idle
    case .disabled: self = .disabled
    }
  }

  static func < (lhs: JobSummary, rhs: JobSummary) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct ListedJob: Equatable {
  let key: JobKey
  let name: String
  let state: JobState
  var nextStart: Date?
  var lastEnd: Date?
}

extension ListedJob: Comparable {
  static func < (lhs: ListedJob, rhs: ListedJob) -> Bool {
    if lhs.group != rhs.group { return lhs.group < rhs.group }
    if lhs.nextStart != rhs.nextStart {
      return lhs.nextStart ?? .distantFuture < rhs.nextStart ?? .distantFuture
    }
    if lhs.latestTime != rhs.latestTime { return lhs.latestTime > rhs.latestTime }
    return (lhs.name, lhs.key.id, lhs.key.workspace.uuidString)
      < (rhs.name, rhs.key.id, rhs.key.workspace.uuidString)
  }

  private var group: Int {
    switch state {
    case .waiting: 0
    case .problem, .failed: 1
    case .running: 2
    case .idle: 3
    case .disabled: 4
    }
  }

  private var latestTime: Date {
    switch state {
    case .waiting(let wait): wait.since
    case .problem(_, since: let at), .failed(at: let at), .running(since: let at): at
    case .idle: nextStart == nil ? lastEnd ?? .distantPast : .distantPast
    case .disabled: .distantPast
    }
  }
}
