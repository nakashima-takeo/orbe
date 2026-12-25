import Foundation

public struct ActiveJobRuns: Equatable, Sendable {
  public private(set) var runs: [JobRun]
  private var ended: [JobRun] = []

  public init(_ runs: [JobRun] = []) { self.runs = runs }

  public subscript(id: UUID) -> JobRun? { runs.first { $0.id == id } }

  public func hasRun(of job: JobKey) -> Bool { runs.contains { Self.isRun($0, of: job) } }

  private static func isRun(_ run: JobRun, of job: JobKey) -> Bool {
    run.caller == nil && run.job == job
  }

  public func hasWaitingRun(of job: JobKey, trigger: String) -> Bool {
    runs.contains { $0.job == job && $0.inputs.triggerID == trigger && $0.isWaiting }
  }

  public mutating func submit(_ run: JobRun) -> Bool {
    requireNew(run)
    switch run.definition.concurrency {
    case .skip: if hasRun(of: run.job) { return false }
    case .queue, .parallel: break
    case .cancelPrevious:
      cancel(reason: "a newer run started") { Self.isRun($0, of: run.job) }
    }
    runs.append(run)
    return true
  }

  public mutating func submitAutomatically(_ run: JobRun, waitsForPreviousRun: Bool) {
    if waitsForPreviousRun {
      requireNew(run)
      runs.append(run)
    } else if !submit(run) {
      dismiss(run, reason: "the previous run has not ended")
    }
  }

  public mutating func dismiss(_ run: JobRun, reason: String) {
    requireNew(run)
    var run = run
    run.dismiss(reason: reason)
    ended.append(run)
  }

  private func requireNew(_ run: JobRun) {
    precondition(
      run.caller == nil && !run.isEnded && self[run.id] == nil,
      "呼ばれた実行か、終わった実行か、受け付け済みの実行")
  }

  public mutating func call(_ run: JobRun) throws(JobOperationError) {
    guard let caller = run.caller, self[caller.run]?[caller.step].state == .running else {
      preconditionFailure("呼ぶステップが動いていない")
    }
    precondition(!runs.contains { $0.caller == caller }, "呼ばれた実行が残っているステップから、もう一度呼んだ")
    var run = run
    if run.isEnded { try run.restart(from: nil) }
    if let pool = pool(for: run) {
      let missing = run.definition.allResources.subtracting(resources(of: pool))
      guard missing.isEmpty else {
        throw JobOperationError(
          reason:
            "job \"\(run.definition.id)\" needs \(missing.quoted), which its caller does not hold")
      }
    }
    runs.append(run)
    update(caller.run) { $0[caller.step].calledRun = run.id }
  }

  public mutating func update<E>(
    _ id: UUID, _ change: (inout JobRun) throws(E) -> Void
  ) throws(E) {
    guard let index = runs.firstIndex(where: { $0.id == id }) else {
      preconditionFailure("終わった実行か、受け付けていない実行")
    }
    var changed = runs[index]
    try change(&changed)
    for caller in runs.compactMap(\.caller) where caller.run == id {
      precondition(
        changed[caller.step].state.isActive,
        "呼ばれた実行が残っている subjob のステップを終わらせた。打ち切るときは、呼ばれた実行を中断する")
    }
    runs[index] = changed
    synchronize()
  }

  public mutating func cancel(reason: String, where matches: (JobRun) -> Bool) {
    for index in runs.indices where matches(runs[index]) { runs[index].stop(reason: reason) }
    synchronize()
  }

  public mutating func markCarriedOver() {
    for index in runs.indices { runs[index].isCarriedOver = true }
  }

  public mutating func takeEnded() -> [JobRun] {
    defer { ended = [] }
    return ended
  }

  public var stepsToStop: [StepAddress] {
    let calling = Set(runs.compactMap(\.caller))
    return runs.filter(\.cancelRequested).flatMap { run in
      run.definition.steps.filter { run[$0.id].state.isActive }
        .map { StepAddress(run: run.id, step: $0.id) }
    }.filter { !calling.contains($0) }
  }

  private mutating func synchronize(recorded: Set<Int> = []) {
    for index in runs.indices {
      guard let caller = runs[index].caller, let parent = self[caller.run], parent.cancelRequested
      else { continue }
      runs[index].stop(reason: parent.reason)
    }
    var recorded = recorded
    var newlyEnded: [JobRun] = []
    for index in runs.indices.reversed() {
      if recorded.contains(index) { runs[index].settle() }
      let run = runs[index]
      if run.isEnded {
        runs.remove(at: index)
        newlyEnded.append(run)
      }
      guard let caller = run.caller, let parent = runs.firstIndex(where: { $0.id == caller.run })
      else { continue }
      guard run.isEnded else {
        runs[parent].setWaitingInput(run.status == .waitingInput, caller.step)
        continue
      }
      recorded.insert(parent)
      if run.status == .succeeded {
        runs[parent].record(caller.step, .init(status: .succeeded), reason: nil)
      } else {
        runs[parent].record(
          caller.step, .init(status: .failed),
          reason: run.reason ?? "job \"\(run.definition.id)\" \(run.status.rawValue)")
      }
    }
    ended += newlyEnded.reversed()
  }
}

public struct JobWait: Equatable, Sendable {
  public enum Cause: Equatable, Sendable {
    case previousRun
    case resources(Set<String>)
  }

  public let run: UUID
  public let step: String?
  public let cause: Cause
}

extension ActiveJobRuns {
  public mutating func startReady(capacities: [String: Int], now: Date) -> [StepAddress] {
    expireWaits(capacities, now)
    var started: [StepAddress] = []
    while let next = candidates(capacities).first(where: { $0.cause == nil }) {
      if let step = next.step {
        runs[next.index].start(step)
        started.append(StepAddress(run: runs[next.index].id, step: step))
      } else {
        runs[next.index].begin()
      }
      synchronize()
    }
    recordWaits(capacities, now)
    return started
  }

  public func waits(capacities: [String: Int]) -> [JobWait] {
    candidates(capacities).compactMap { candidate in
      candidate.cause.map {
        JobWait(run: runs[candidate.index].id, step: candidate.step, cause: $0)
      }
    }
  }

  public var nextWaitDeadline: Date? {
    runs.flatMap { run in
      let since = [run.stage.waitingSince] + run.steps.values.map(\.state.waitingSince)
      return since.compactMap { $0.flatMap(run.waitDeadline) }
    }.min()
  }

  private mutating func expireWaits(_ capacities: [String: Int], _ now: Date) {
    var expired: Set<Int> = []
    for candidate in candidates(capacities) {
      let run = runs[candidate.index]
      guard let since = run.waitingSince(candidate.step),
        let limit = run.definition.waitTimeoutSeconds, let deadline = run.waitDeadline(since),
        deadline <= now
      else { continue }
      let cause = candidate.cause.map { "for \($0.text)" } ?? "to start"
      runs[candidate.index].expire(
        candidate.step, reason: "waited \(limit) s (waitTimeoutSeconds) \(cause)")
      expired.insert(candidate.index)
    }
    if !expired.isEmpty { synchronize(recorded: expired) }
  }

  private mutating func recordWaits(_ capacities: [String: Int], _ now: Date) {
    for candidate in candidates(capacities)
    where runs[candidate.index].waitingSince(candidate.step) == nil {
      if let step = candidate.step {
        runs[candidate.index][step].state = .queued(since: now)
      } else {
        runs[candidate.index].stage = .waiting(since: now)
      }
    }
  }

  private struct Candidate {
    let index: Int
    let step: String?
    let cause: JobWait.Cause?
  }

  private func candidates(_ capacities: [String: Int]) -> [Candidate] {
    var begun: [JobKey: Int] = [:]
    for run in runs where run.caller == nil && !run.isWaiting { begun[run.job, default: 0] += 1 }
    let inUse = usage()
    func shortage(of resources: Set<String>, in pool: Holder?) -> JobWait.Cause? {
      let busy = resources.filter { name in
        let capacity = pool == nil ? capacities[name] ?? 1 : 1
        return inUse[pool, default: [:]][name, default: 0] >= capacity
      }
      return busy.isEmpty ? nil : .resources(busy)
    }
    var waiting: Set<JobKey> = []
    return priority.flatMap { index -> [Candidate] in
      let run = runs[index]
      guard run.isWaiting else {
        let pool = poolForSteps(of: run)
        return run.definition.steps.filter { run[$0.id].state.isQueued }
          .map { Candidate(index: index, step: $0.id, cause: shortage(of: $0.resources, in: pool)) }
      }
      let isBehind =
        run.caller == nil
        && (!waiting.insert(run.job).inserted
          || begun[run.job, default: 0] >= run.definition.concurrency.limit)
      let cause =
        isBehind ? .previousRun : shortage(of: run.definition.resources, in: pool(for: run))
      return [Candidate(index: index, step: nil, cause: cause)]
    }
  }

  private var priority: [Int] {
    var ranks: [UUID: Int] = [:]
    let ordered = runs.enumerated().map { index, run in
      let rank = run.caller.flatMap { ranks[$0.run] } ?? index
      ranks[run.id] = rank
      return (rank, index)
    }
    return ordered.sorted(by: <).map(\.1)
  }
}

extension StepRun.State {
  fileprivate var waitingSince: Date? {
    if case .queued(let since) = self { since } else { nil }
  }
}

extension JobRun.Stage {
  fileprivate var waitingSince: Date? {
    if case .waiting(let since) = self { since } else { nil }
  }
}

extension JobRun {
  fileprivate func waitingSince(_ step: String?) -> Date? {
    if let step { self[step].state.waitingSince } else { stage.waitingSince }
  }

  fileprivate func waitDeadline(_ since: Date) -> Date? {
    definition.waitTimeoutSeconds.map { since.addingTimeInterval(TimeInterval($0)) }
  }
}

extension JobWait.Cause {
  fileprivate var text: String {
    switch self {
    case .previousRun: "the previous run to end"
    case .resources(let names): names.quoted
    }
  }
}

extension ActiveJobRuns {
  private struct Holder: Hashable {
    let run: UUID
    let step: String?
  }

  private func pool(for run: JobRun) -> Holder? {
    guard let caller = run.caller, let parent = self[caller.run] else { return nil }
    return parent.definition.step(caller.step).resources.isEmpty
      ? poolForSteps(of: parent) : Holder(run: parent.id, step: caller.step)
  }

  private func poolForSteps(of run: JobRun) -> Holder? {
    run.definition.resources.isEmpty ? pool(for: run) : Holder(run: run.id, step: nil)
  }

  private func resources(of holder: Holder) -> Set<String> {
    guard let run = self[holder.run] else { return [] }
    return holder.step.map { run.definition.step($0).resources } ?? run.definition.resources
  }

  private func usage() -> [Holder?: [String: Int]] {
    var result: [Holder?: [String: Int]] = [:]
    func take(_ resources: Set<String>, from pool: Holder?) {
      for name in resources { result[pool, default: [:]][name, default: 0] += 1 }
    }
    for run in runs where !run.isWaiting {
      take(run.definition.resources, from: pool(for: run))
      let pool = poolForSteps(of: run)
      for step in run.definition.steps where run[step.id].state.isActive {
        take(step.resources, from: pool)
      }
    }
    return result
  }
}

extension JobConcurrency {
  var limit: Int {
    switch self {
    case .skip, .queue, .cancelPrevious: 1
    case .parallel(let limit): limit
    }
  }
}
