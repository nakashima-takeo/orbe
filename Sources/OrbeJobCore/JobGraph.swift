import Foundation

public struct JobKey: Hashable, Sendable {
  public let workspace: UUID
  public let id: String

  public init(workspace: UUID, id: String) {
    self.workspace = workspace
    self.id = id
  }
}

public struct JobGraph: Sendable {
  public struct User: Equatable, Sendable {
    public let job: JobKey
    public let place: String
  }

  public static let longestNest = 10

  private let jobs: [JobKey: JobDefinition]
  private let calendars: Set<String>
  private let resources: Set<String>
  private let workspaces: Set<UUID>
  private let callers: [JobKey: [JobKey]]
  private let followers: [JobKey: [JobKey]]

  public init(
    _ jobs: [JobKey: JobDefinition], calendars: Set<String>, resources: Set<String>,
    workspaces: Set<UUID>
  ) {
    var callers: [JobKey: [JobKey]] = [:]
    var followers: [JobKey: [JobKey]] = [:]
    for (key, job) in Self.sorted(jobs) {
      for call in job.calls(from: key.workspace) { callers[call.target, default: []].append(key) }
      for watch in job.watches(from: key.workspace) {
        followers[watch.target, default: []].append(key)
      }
    }
    self.jobs = jobs
    self.calendars = calendars
    self.resources = resources
    self.workspaces = workspaces
    self.callers = callers
    self.followers = followers
  }

  private static func sorted(
    _ jobs: [JobKey: JobDefinition]
  ) -> [(key: JobKey, value: JobDefinition)] {
    jobs.sorted {
      ($0.key.id, $0.key.workspace.uuidString) < ($1.key.id, $1.key.workspace.uuidString)
    }
  }

  public func issues(of key: JobKey) -> [JobDefinitionIssue] {
    guard let job = jobs[key] else {
      preconditionFailure("調べるジョブは、全体に含めて渡す")
    }
    let log = IssueLog()
    for call in job.calls(from: key.workspace) {
      if let target = jobs[call.target] {
        checkParams(of: job.steps[call.index], for: target, "steps[\(call.index)].params", log)
      } else {
        log.report(call.place, "unknown job \(name(of: call.target, from: key))")
      }
    }
    for watch in job.watches(from: key.workspace) {
      let workspace = watch.target.workspace
      if workspace != key.workspace, !workspaces.contains(workspace) {
        log.report(
          "triggers[\(watch.index)].workspaceId", "unknown workspace \(workspace.uuidString)")
      } else if jobs[watch.target] == nil {
        log.report(watch.place, "unknown job \(name(of: watch.target, from: key))")
      }
    }
    for use in job.calendarUses where !calendars.contains(use.calendar) {
      log.report(use.place, "unknown calendar \"\(use.calendar)\"")
    }
    let started = Reachability(from: key) { calls(from: $0) + (followers[$0] ?? []) }
    if let cycle = started.cycle {
      let place = placeOfLink(in: job, key, next: cycle[1], previous: cycle[cycle.count - 2])
      log.report(place, "cycle: \(route(cycle, from: key))")
    } else {
      checkNest(of: job, key, log)
      checkHeldResources(around: key, log)
    }
    return log.issues
  }

  public func warnings(of key: JobKey) -> [JobDefinitionIssue] {
    guard let job = jobs[key] else { return [] }
    let unregistered = job.resourceUses.flatMap { use in
      use.resources.subtracting(resources).sorted().map {
        JobDefinitionIssue(
          place: use.place, reason: "resource \"\($0)\" is not registered; its capacity is 1")
      }
    }
    return unregistered + job.missedChanges
  }

  public func users(of key: JobKey) -> [User] {
    Self.sorted(jobs).flatMap { user, job in
      (job.calls(from: user.workspace) + job.watches(from: user.workspace))
        .filter { $0.target == key }.map { User(job: user, place: $0.place) }
    }
  }

  public func users(ofCalendar calendar: String) -> [User] {
    Self.sorted(jobs).flatMap { user, job in
      job.calendarUses.filter { $0.calendar == calendar }.map { User(job: user, place: $0.place) }
    }
  }

  private func calls(from key: JobKey) -> [JobKey] {
    jobs[key]?.calls(from: key.workspace).map(\.target) ?? []
  }

  private func checkParams(
    of step: JobStep, for target: JobDefinition, _ place: String, _ log: IssueLog
  ) {
    guard case .subjob(_, let given) = step.action else { return }
    for (name, template) in given.sorted(by: { $0.key < $1.key }) {
      let place = JSONCursor.join(place, name)
      guard let param = target.params[name] else {
        log.report(place, "job \"\(target.id)\" has no param \"\(name)\"")
        continue
      }
      guard template.references.isEmpty else { continue }
      do {
        _ = try param.accept(template.value(JobValues(triggerKind: .manual)))
      } catch { log.report(place, error.reason) }
    }
    for name in target.params.keys.sorted()
    where target.params[name]?.defaultValue == nil && given[name] == nil {
      log.report(place, "job \"\(target.id)\" needs param \"\(name)\"")
    }
  }

  private func checkNest(of job: JobDefinition, _ key: JobKey, _ log: IssueLog) {
    let above = longestPath(from: key) { callers[$0] ?? [] }
    let below = longestPath(from: key, next: calls)
    let path = Array(above.reversed() + below.dropFirst())
    guard path.count - 1 > Self.longestNest else { return }
    let place = below.count > 1 ? placeOfLink(in: job, key, next: below[1], previous: nil) : "id"
    log.report(
      place, "subjobs nest more than \(Self.longestNest) levels: \(route(path, from: key))")
  }

  private func longestPath(from key: JobKey, next: (JobKey) -> [JobKey]) -> [JobKey] {
    var longest = [key]
    var paths = [longest]
    while let first = paths.first, first.count <= Self.longestNest + 2 {
      longest = first
      var reached: Set<JobKey> = []
      paths = paths.flatMap { path in
        next(path[path.count - 1]).filter { reached.insert($0).inserted }.map { path + [$0] }
      }
    }
    return longest
  }

  private func checkHeldResources(around key: JobKey, _ log: IssueLog) {
    for call in jobs[key]?.calls(from: key.workspace) ?? [] {
      if let wait = wait(of: call.target, under: call, of: key) {
        log.report(call.place, wait.reason)
      }
    }
    let ancestors = Reachability(from: key) { callers[$0] ?? [] }.nodes
    for holder in ancestors {
      for call in jobs[holder]?.calls(from: holder.workspace) ?? []
      where call.target == key || ancestors.contains(call.target) {
        if let wait = wait(of: key, under: call, of: holder) {
          log.report(placeOfRequest(for: wait.missing, in: key), wait.reason)
        }
      }
    }
  }

  private func wait(
    of requester: JobKey, under call: JobDefinition.Link, of holder: JobKey
  ) -> (missing: Set<String>, reason: String)? {
    guard let job = jobs[holder] else { return nil }
    let step = job.steps[call.index]
    let held = step.resources.isEmpty ? job.resources : step.resources
    guard !held.isEmpty else { return nil }
    let missing = requested(by: requester).subtracting(held)
    guard !missing.isEmpty else { return nil }
    let owner =
      step.resources.isEmpty ? "job \"\(job.id)\"" : "step \"\(step.id)\" of \"\(job.id)\""
    return (
      missing,
      "job \"\(requester.id)\" would wait for \(missing.quoted) while \(owner) holds \(held.quoted); "
        + "add it to the resources of \(owner)"
    )
  }

  private func requested(by key: JobKey) -> Set<String> {
    let called = Reachability(from: key, next: calls).nodes
    return ([key] + called).compactMap { jobs[$0] }.reduce(into: []) {
      $0.formUnion($1.allResources)
    }
  }

  private func placeOfRequest(for resources: Set<String>, in key: JobKey) -> String {
    guard let job = jobs[key], job.resources.isDisjoint(with: resources) else { return "resources" }
    if let index = job.steps.firstIndex(where: { !$0.resources.isDisjoint(with: resources) }) {
      return "steps[\(index)].resources"
    }
    let call = job.calls(from: key.workspace).first {
      !requested(by: $0.target).isDisjoint(with: resources)
    }
    return call?.place ?? "id"
  }

  private func placeOfLink(
    in job: JobDefinition, _ key: JobKey, next: JobKey, previous: JobKey?
  ) -> String {
    let call = job.calls(from: key.workspace).first { $0.target == next }
    let watch = job.watches(from: key.workspace).first { $0.target == previous }
    return call?.place ?? watch?.place ?? "id"
  }

  private func route(_ path: [JobKey], from key: JobKey) -> String {
    path.map { $0.workspace == key.workspace ? $0.id : name(of: $0, from: key) }
      .joined(separator: " -> ")
  }

  private func name(of job: JobKey, from key: JobKey) -> String {
    job.workspace == key.workspace
      ? "\"\(job.id)\" in this workspace"
      : "\"\(job.id)\" in workspace \(job.workspace.uuidString)"
  }
}

extension JobDefinition {
  fileprivate struct Link {
    let target: JobKey
    let index: Int
    let place: String
  }

  fileprivate func calls(from workspace: UUID) -> [Link] {
    steps.enumerated().compactMap { index, step in
      guard case .subjob(let id, _) = step.action else { return nil }
      return Link(
        target: JobKey(workspace: workspace, id: id), index: index, place: "steps[\(index)].job")
    }
  }

  fileprivate func watches(from workspace: UUID) -> [Link] {
    triggers.enumerated().compactMap { index, trigger in
      guard case .event(.jobCompleted(let id, let other, _), _) = trigger.source else { return nil }
      return Link(
        target: JobKey(workspace: other ?? workspace, id: id), index: index,
        place: "triggers[\(index)].job")
    }
  }

  fileprivate var calendarUses: [(calendar: String, place: String)] {
    triggers.enumerated().compactMap { index, trigger in
      let calendar =
        switch trigger.source {
        case .schedule(let schedule): schedule.calendar
        case .event(_, let gate): gate.calendar
        }
      return calendar.map { ($0, "triggers[\(index)].calendar") }
    }
  }

  fileprivate var resourceUses: [(resources: Set<String>, place: String)] {
    [(resources, "resources")]
      + steps.enumerated().map { ($1.resources, "steps[\($0)].resources") }
  }

  fileprivate var missedChanges: [JobDefinitionIssue] {
    guard concurrency == .skip else { return [] }
    return triggers.enumerated().filter { $1.kind == .watchCommand }.map { index, _ in
      JobDefinitionIssue(
        place: "triggers[\(index)]",
        reason: "a change made during a run, or between the last check and the start of that run, "
          + "does not start the job; to start it after the run, set concurrency to "
          + "{\"kind\":\"queue\"}")
    }
  }

  public var calendars: Set<String> { Set(calendarUses.map(\.calendar)) }

  public var watchedWorkspaces: Set<UUID> {
    Set(
      triggers.compactMap { trigger in
        guard case .event(.jobCompleted(_, let workspace, _), _) = trigger.source else {
          return nil
        }
        return workspace
      })
  }
}
