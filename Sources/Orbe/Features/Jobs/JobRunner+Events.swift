import Foundation
import OrbeJobCore

struct EventTrigger {
  let address: TriggerAddress
  let definition: JobDefinition
  let rules: EventRules
  var state: EventTriggerState
  var hadRun = false
  var needsCheckAfterRun = false
  var checkRetryAt: Date?
  var reported: [TriggerProblem.Kind: String] = [:]

  mutating func noteRun() {
    hadRun = true
    needsCheckAfterRun = true
  }

  mutating func renewBasis() { hadRun = needsCheckAfterRun }

  mutating func repeatCheck(startedAs started: EventTrigger) {
    if hadRun, started.needsCheckAfterRun { needsCheckAfterRun = true }
  }

  mutating func inheritRun(from previous: EventTrigger) {
    hadRun = previous.hadRun
    needsCheckAfterRun = previous.needsCheckAfterRun
  }
}

struct TriggerProblem: Equatable {
  enum Kind: Hashable {
    case stopped
    case condition
    case check
  }

  let trigger: TriggerAddress
  let jobName: String
  let kind: Kind
  let reason: String
}

enum EventOutcome: Equatable {
  case accepted(UUID)
  case pending
  case skipped(UUID)
  case closed
  case notMatched
  case stopped(reason: String)
  case failed(run: UUID, reason: String)
}

struct EmittedEvent: Equatable {
  let trigger: TriggerAddress
  let outcome: EventOutcome
}

extension JobRunner {
  func emit(_ event: String, payload: JSONValue, in workspace: UUID) throws -> [EmittedEvent] {
    try requireReady()
    try requireWorkspace(workspace)
    return try perform { runs, changes in
      let receivers = eventTriggers.keys.filter {
        $0.job.workspace == workspace && eventTriggers[$0]?.rules.source == .customEvent(event)
      }
      return try receivers.sorted().map { address in
        EmittedEvent(
          trigger: address,
          outcome: try accept(
            payload, at: address, asOf: currentTime(), in: &runs, &changes))
      }
    }
  }

  func takeEndedRuns(
    from runs: inout ActiveJobRuns, _ changes: inout JobStateChanges
  ) throws -> [JobRun] {
    var completed = try changes.runs.filter {
      try $0.isEnded && store.run($0.id)?.status != $0.status
    }
    var ended: [JobRun] = []
    repeat {
      for run in completed { try accept(completionOf: run, in: &runs, &changes) }
      completed = runs.takeEnded()
      ended += completed
    } while !completed.isEmpty
    return ended
  }

  private func accept(
    completionOf run: JobRun, in runs: inout ActiveJobRuns, _ changes: inout JobStateChanges
  ) throws {
    let receivers = eventTriggers.values.filter {
      $0.rules.source.isCompleted(by: run, in: $0.address.job.workspace)
    }
    for address in receivers.map(\.address).sorted() {
      _ = try accept(
        run.completionPayload, at: address, asOf: currentTime(), in: &runs, &changes)
    }
  }

  private func accept(
    _ payload: JSONValue, at address: TriggerAddress, asOf time: Date,
    in runs: inout ActiveJobRuns, _ changes: inout JobStateChanges
  ) throws -> EventOutcome {
    let event = TriggerEvent(
      at: time, payload: payload, isDuringRun: runs.hasRun(of: address.job))
    return try accept(event, at: address, asOf: time, in: &runs, &changes)
  }

  func accept(
    _ event: TriggerEvent, at address: TriggerAddress, asOf time: Date,
    in runs: inout ActiveJobRuns, _ changes: inout JobStateChanges
  ) throws -> EventOutcome {
    guard let trigger = eventTriggers[address] else {
      preconditionFailure("表に無いきっかけのできごと")
    }
    var state = changes.triggers[address] ?? trigger.state
    let reception = state.receive(event, by: trigger.rules)
    if state != trigger.state { changes.triggers[address] = state }
    switch reception {
    case .pending:
      clearReport(.condition, of: address)
      return try launchPending(address, at: time, in: &runs, &changes) ?? .pending
    case .stopped: return .stopped(reason: state.stop?.reason ?? "")
    case .closed: return .closed
    case .notMatched:
      clearReport(.condition, of: address)
      return .notMatched
    case .failed(let reason):
      return try refuse(trigger, event.payload, reason, in: &runs, &changes)
    case .missed:
      let run = try run(of: trigger, event.payload)
      let reason =
        trigger.rules.trigger.kind == .watchCommand
        ? "the change may have been made by the job's own run"
        : "occurred before the previous run ended"
      runs.dismiss(run, reason: reason)
      changes.runs.append(run)
      return .skipped(run.id)
    }
  }

  private func launchPending(
    _ address: TriggerAddress, at time: Date, in runs: inout ActiveJobRuns,
    _ changes: inout JobStateChanges
  ) throws -> EventOutcome? {
    guard let trigger = eventTriggers[address] else { return nil }
    var state = changes.triggers[address] ?? trigger.state
    let isBlocked = trigger.rules.skipsDuringRun && runs.hasRun(of: address.job)
    guard let launch = state.launchPending(at: time, by: trigger.rules, isBlocked: isBlocked)
    else { return nil }
    changes.triggers[address] = state
    switch launch {
    case .launched(let payload), .missed(let payload):
      let run = try run(of: trigger, payload)
      runs.submitAutomatically(run, waitsForPreviousRun: false)
      changes.runs.append(run)
      return isBlocked ? .skipped(run.id) : .accepted(run.id)
    case .stopped: return .stopped(reason: state.stop?.reason ?? "")
    case .neverOpens: return .closed
    }
  }

  private func refuse(
    _ trigger: EventTrigger, _ payload: JSONValue, _ reason: String,
    in runs: inout ActiveJobRuns, _ changes: inout JobStateChanges
  ) throws -> EventOutcome {
    let reason = "when: \(reason)"
    let run = try run(of: trigger, payload)
    runs.dismiss(run, reason: reason)
    changes.runs.append(run)
    report(.condition, reason, of: trigger.address)
    return .failed(run: run.id, reason: reason)
  }

  private func run(of trigger: EventTrigger, _ payload: JSONValue) throws -> JobRun {
    let id = UUID()
    let inputs = JobValues(
      params: try trigger.definition.resolveParams([:]), triggerID: trigger.address.trigger,
      triggerKind: trigger.rules.trigger.kind, payload: payload == .null ? nil : payload,
      artifacts: try store.artifacts(of: id).path)
    return JobRun(
      id: id, workspace: trigger.address.job.workspace, definition: trigger.definition,
      inputs: inputs)
  }
}

extension JobRunner {
  func launchDueEvents(at time: Date) throws {
    let due = eventTriggers.values.compactMap { trigger in
      trigger.state.nextLaunch(by: trigger.rules, now: time).map { ($0, trigger.address) }
    }.filter { $0.0 <= time }.sorted { $0 < $1 }
    var next = runs
    var changes = JobStateChanges()
    for (_, address) in due { _ = try launchPending(address, at: time, in: &next, &changes) }
    guard changes != JobStateChanges() else { return }
    follow(try startAndSave(next, adding: changes))
  }

  func nextEventLaunch(after time: Date) -> Date? {
    eventTriggers.values.compactMap { $0.state.nextLaunch(by: $0.rules, now: time) }.min()
  }

  func eventStates(of job: JobKey) throws -> [String: EventTriggerState] {
    try requireReady()
    return try store.eventStates(of: job)
  }

  func nextLaunch(of address: TriggerAddress) -> Date? {
    eventTriggers[address].flatMap { $0.state.nextLaunch(by: $0.rules, now: currentTime()) }
  }

  func loadEventTriggers() throws {
    let calendars = try readableCalendars()
    let time = currentTime()
    var loaded: [TriggerAddress: EventTrigger] = [:]
    for job in try store.jobs() where job.isEnabled && hasWorkspace(job.key.workspace) {
      guard let definition = try? job.definition.get() else { continue }
      let rules = definition.triggers.compactMap {
        EventRules($0, of: definition, calendars: calendars, localTimeZone: localTimeZone)
      }
      guard !rules.isEmpty else { continue }
      let states = try store.eventStates(of: job.key)
      for rules in rules {
        let address = TriggerAddress(job: job.key, trigger: rules.trigger.id)
        var trigger = EventTrigger(
          address: address, definition: definition, rules: rules,
          state: states[rules.trigger.id] ?? EventTriggerState())
        trigger.state.clamp(to: time)
        if let previous = eventTriggers[address] {
          trigger.inheritRun(from: previous)
          if previous.rules.trigger == rules.trigger {
            trigger.state.inheritLaunches(from: previous.state)
            trigger.checkRetryAt = previous.checkRetryAt
            trigger.reported = previous.reported
          }
        }
        loaded[address] = trigger
      }
    }
    eventTriggers = loaded
    areEventTriggersOutdated = false
    for address in loaded.keys { reportStop(of: address) }
  }
}

extension JobRunner {
  func reportStop(of address: TriggerAddress) {
    if let stop = eventTriggers[address]?.state.stop {
      report(.stopped, stop.reason, of: address)
    } else {
      clearReport(.stopped, of: address)
    }
  }

  func report(_ kind: TriggerProblem.Kind, _ reason: String, of address: TriggerAddress) {
    guard let trigger = eventTriggers[address], trigger.reported[kind] != reason else { return }
    eventTriggers[address]?.reported[kind] = reason
    let problem = TriggerProblem(
      trigger: address, jobName: trigger.definition.name ?? address.job.id, kind: kind,
      reason: reason)
    NSLog("%@", "[jobs] trigger problem: \(problem)")
  }

  func clearReport(_ kind: TriggerProblem.Kind, of address: TriggerAddress) {
    eventTriggers[address]?.reported[kind] = nil
  }
}

extension TriggerAddress: Comparable {
  static func < (lhs: TriggerAddress, rhs: TriggerAddress) -> Bool {
    (lhs.job.workspace.uuidString, lhs.job.id, lhs.trigger)
      < (rhs.job.workspace.uuidString, rhs.job.id, rhs.trigger)
  }
}
