import Foundation
import OrbeJobCore

struct JobNotice: Equatable {
  enum Event: Equatable {
    case waitingInput(run: UUID, ConversationWait)
    case failed(run: UUID)
    case succeeded(run: UUID)
    case triggerProblem(EventTriggerState.Problem, trigger: String)
  }

  let job: JobKey
  let name: String
  let event: Event

  var wait: ConversationWait? {
    if case .waitingInput(_, let wait) = event { wait } else { nil }
  }

  var run: UUID? {
    switch event {
    case .waitingInput(let run, _), .failed(let run), .succeeded(let run): run
    case .triggerProblem: nil
    }
  }

  var isTriggerProblem: Bool {
    if case .triggerProblem = event { true } else { false }
  }
}

struct ConversationWait: Equatable {
  let id = UUID()
  let conversation: UUID
  let since: TimerClock.Instant
}

extension JobNotice {
  private init?(
    _ job: JobKey, _ definition: JobDefinition, _ event: Event, _ kind: JobNotify.Event
  ) {
    guard definition.notify.includes(kind) else { return nil }
    self.init(job: job, name: definition.name ?? definition.id, event: event)
  }

  private init?(_ run: JobRun, _ event: Event, _ kind: JobNotify.Event) {
    self.init(run.job, run.definition, event, kind)
  }

  init?(_ wait: ConversationWait, in outermost: JobRun) {
    self.init(outermost, .waitingInput(run: outermost.id, wait), .waitingInput)
  }

  init?(ended run: JobRun) {
    guard run.caller == nil else { return nil }
    switch run.status {
    case .failed: self.init(run, .failed(run: run.id), .failed)
    case .succeeded: self.init(run, .succeeded(run: run.id), .succeeded)
    default: return nil
    }
  }

  init?(_ problem: EventTriggerState.Problem, of trigger: EventTrigger) {
    self.init(
      trigger.address.job, trigger.definition,
      .triggerProblem(problem, trigger: trigger.address.trigger),
      problem == .stopped ? .triggerStopped : .failed)
  }
}

extension JobRunner {
  func apply(_ states: [TriggerAddress: EventTriggerState]) -> [JobNotice] {
    states.sorted { $0.key < $1.key }.flatMap { address, state -> [JobNotice] in
      let known = eventTriggers[address]?.state.problems ?? []
      eventTriggers[address]?.state = state
      guard let trigger = eventTriggers[address] else { return [] }
      return state.problems.filter { !known.contains($0) }
        .compactMap { JobNotice($0, of: trigger) }
    }
  }

  var triggerProblemNotices: [JobNotice] {
    eventTriggers.values.flatMap { trigger in
      trigger.state.problems.compactMap { JobNotice($0, of: trigger) }
    }
  }

  func takeWaitNotices() -> [JobNotice] {
    conversations.filter { $0.wait != $0.consideredWait }.compactMap { running in
      running.consideredWait = running.wait
      return waitNotice(of: running)
    }
  }

  var waitNotices: [JobNotice] {
    conversations.filter { $0.wait == $0.consideredWait }
      .compactMap { running in
        running.wait.flatMap { wait in waitNotice(of: running).map { (wait.since, $0) } }
      }
      .sorted { $0.0 < $1.0 }.map(\.1)
  }

  private func waitNotice(of running: RunningConversation) -> JobNotice? {
    guard let wait = running.wait, let run = runs[running.address.run] else { return nil }
    return JobNotice(wait, in: runs.callers(of: run).last ?? run)
  }
}

extension ActiveJobRuns {
  func callers(of run: JobRun) -> [JobRun] {
    Array(sequence(first: run) { run in run.caller.flatMap { self[$0.run] } }.dropFirst())
  }
}
