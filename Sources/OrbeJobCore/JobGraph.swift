import Foundation

/// ジョブを区別するキー。ID が重ならないのは、同じワークスペースの中だけ。
public struct JobKey: Hashable, Sendable {
  public let workspace: UUID
  public let id: String

  public init(workspace: UUID, id: String) {
    self.workspace = workspace
    self.id = id
  }
}

/// 登録済みのジョブ全体の、`subjob` の呼び出しと、完了での起動のつながり。
public struct JobGraph: Sendable {
  /// `subjob` の入れ子の上限。
  private static let longestNest = 10

  private let jobs: [JobKey: JobDefinition]
  /// そのジョブを `subjob` で呼ぶジョブ。
  private let callers: [JobKey: [JobKey]]
  /// そのジョブの完了をきっかけにするジョブ。
  private let followers: [JobKey: [JobKey]]

  public init(_ jobs: [JobKey: JobDefinition]) {
    var callers: [JobKey: [JobKey]] = [:]
    var followers: [JobKey: [JobKey]] = [:]
    let sorted = jobs.sorted {
      ($0.key.id, $0.key.workspace.uuidString) < ($1.key.id, $1.key.workspace.uuidString)
    }
    for (key, job) in sorted {
      for call in job.calls(from: key.workspace) { callers[call.target, default: []].append(key) }
      for watch in job.watches(from: key.workspace) {
        followers[watch.target, default: []].append(key)
      }
    }
    self.jobs = jobs
    self.callers = callers
    self.followers = followers
  }

  /// `key` の定義が、ほかのジョブとの間に持つ誤り。`key` を登録した後の全体から作ったグラフに対して呼ぶ。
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
    for watch in job.watches(from: key.workspace) where jobs[watch.target] == nil {
      log.report(watch.place, "unknown job \(name(of: watch.target, from: key))")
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

  private func calls(from key: JobKey) -> [JobKey] {
    jobs[key]?.calls(from: key.workspace).map(\.target) ?? []
  }

  /// 呼ばれる側の変更で合わなくなった呼び出しは、呼ばれる側の誤りにはしない。誤りにすると、両方を直すときに、どちらも先に登録できなくなる。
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
        let value = try template.value(JobValues(triggerKind: .manual))
        if param.accept(value) == nil { log.report(place, param.mismatch(value)) }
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

  /// `key` から `next` をたどる最も長い経路。上限を超えたところで打ち切る。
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

  /// 呼ぶ側がリソースを確保したまま、呼び出したジョブが別のリソースを待つ組み合わせ。2 つの実行が、互いの確保したリソースを待って止まる。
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

  /// `requester` が求めるのに、`holder` が `call` の間に確保していないリソース。
  private func wait(
    of requester: JobKey, under call: JobDefinition.Link, of holder: JobKey
  ) -> (missing: Set<String>, reason: String)? {
    guard let job = jobs[holder] else { return nil }
    let step = job.steps[call.index]
    let held = step.resources.isEmpty ? job.resources : step.resources
    let missing = requested(by: requester).subtracting(held)
    guard !held.isEmpty, !missing.isEmpty else { return nil }
    let owner =
      step.resources.isEmpty ? "job \"\(job.id)\"" : "step \"\(step.id)\" of \"\(job.id)\""
    return (
      missing,
      "job \"\(requester.id)\" would wait for \(missing.quoted) while \(owner) holds \(held.quoted); "
        + "add it to the resources of \(owner)"
    )
  }

  /// `key` のジョブと、その先で呼ばれるジョブが求めるリソース。
  private func requested(by key: JobKey) -> Set<String> {
    let called = Reachability(from: key, next: calls).nodes
    return ([key] + called).compactMap { jobs[$0] }.reduce(into: []) { result, job in
      result.formUnion(job.resources)
      for step in job.steps { result.formUnion(step.resources) }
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

  /// つながりを書いた場所。次へのつながりも前からのつながりも相手の定義に書かれていれば、相手が指している `id`。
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
  /// ほかのジョブへのつながり 1 つ。
  fileprivate struct Link {
    let target: JobKey
    /// `steps` か `triggers` の中の番号。
    let index: Int
    let place: String
  }

  /// `subjob` の呼び出し。呼べるのは、同じワークスペースのジョブだけ。
  fileprivate func calls(from workspace: UUID) -> [Link] {
    steps.enumerated().compactMap { index, step in
      guard case .subjob(let id, _) = step.action else { return nil }
      return Link(
        target: JobKey(workspace: workspace, id: id), index: index, place: "steps[\(index)].job")
    }
  }

  /// このジョブがきっかけにしている、ほかのジョブの完了。
  fileprivate func watches(from workspace: UUID) -> [Link] {
    triggers.enumerated().compactMap { index, trigger in
      guard case .event(.jobCompleted(let id, let other, _), _) = trigger.source else { return nil }
      return Link(
        target: JobKey(workspace: other ?? workspace, id: id), index: index,
        place: "triggers[\(index)].job")
    }
  }
}
