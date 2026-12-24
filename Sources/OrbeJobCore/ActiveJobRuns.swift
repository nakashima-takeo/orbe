import Foundation

/// 終わっていない実行の全体。どの実行とステップを今始めるかを、多重起動の指定とリソースの空きから決める。
///
/// 実行を受け付けるか、状態を変えた後は、毎回、次の順に進める。
/// 1. `startReady` を呼び、初めてステップの始まった実行に、動くフォルダを決める（`setDirectory`）。
/// 2. 変わった実行を、`takeEnded` で取り出したものも含め、まとめて 1 つのトランザクションで保存する。呼んだ実行と呼ばれた実行を
///    別々に保存すると、間で強制終了したときに食い違い、作り直した後に異常終了する。操作した実行のほかも変わるので、変わった実行は、
///    前後の `runs` を比べて求める。
/// 3. 始まったステップを動かす。`subjob` は、中断を求めた後でも `call` する。保存より先に動かすと、強制終了の後に、動いていたかも
///    しれないステップを見分けられない。
/// 4. `stepsToStop` を止める。
public struct ActiveJobRuns: Equatable, Sendable {
  /// 受け付けた順。呼ばれた実行は、必ず、呼んだ実行より後にある。
  public private(set) var runs: [JobRun]
  private var ended: [JobRun] = []

  /// `runs` は、受け付けた順に渡す。
  public init(_ runs: [JobRun] = []) { self.runs = runs }

  public subscript(id: UUID) -> JobRun? { runs.first { $0.id == id } }

  /// ジョブの終わっていない実行があるか。
  public func hasRun(of job: JobKey) -> Bool { runs.contains { Self.isRun($0, of: job) } }

  /// ほかのジョブから呼ばれた実行は、多重起動の指定が及ばないので含まない。
  private static func isRun(_ run: JobRun, of job: JobKey) -> Bool {
    run.caller == nil && run.job == job
  }

  /// このきっかけで起動し、まだ始まっていない実行があるか。
  public func hasWaitingRun(of job: JobKey, trigger: String) -> Bool {
    runs.contains { $0.job == job && $0.inputs.triggerID == trigger && $0.isWaiting }
  }

  /// 人の操作で起動した実行を受け付ける。同じジョブの実行が終わっていないために起動しないときは、受け付けずに false を返す。
  /// 渡せるのは、終わっていない実行だけ。終わった実行は、操作した後も終わったままのことがあるので、`isEnded` を確かめてから渡す。
  /// 受け付け済みの実行への操作は、`update` で行う。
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

  /// 自動で起動した実行を受け付ける。渡せる実行は、`submit` と同じ。`submit` が受け付けないときは、見送った実行として終わらせる。
  /// `waitsForPreviousRun` なら、多重起動の指定によらず、見送りも中断もせずに順番を待つ。`parallel` なら、`limit` までは同時に動く。
  public mutating func submitAutomatically(_ run: JobRun, waitsForPreviousRun: Bool) {
    if waitsForPreviousRun {
      requireNew(run)
      runs.append(run)
    } else if !submit(run) {
      dismiss(run, reason: "the previous run has not ended")
    }
  }

  /// 起動しなかったことを残すために、見送った実行として終わらせる。渡せる実行は、`submit` と同じ。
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

  /// 始めた `subjob` のステップから、ジョブを呼ぶ。終わった実行（ステップの `calledRun`）を渡すと、指定なしの `rerun` が選ぶのと同じステップから続ける。
  /// 呼ばれた実行が `runs` に残っているステップからは、もう一度呼べない。作り直した後も、残っていれば呼ばずに続ける。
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
        // 呼ぶ側が始まった後に、呼ばれるジョブの定義が変わると起こる。受け付けると、全体の空きを調べずに始まるので、
        // ほかの実行と同時に同じリソースを使うことがある。
        throw JobOperationError(
          reason:
            "job \"\(run.definition.id)\" needs \(missing.quoted), which its caller does not hold")
      }
    }
    runs.append(run)
    update(caller.run) { $0[caller.step].calledRun = run.id }
  }

  /// 1 つの実行の状態を変え、呼んだ実行と呼ばれた実行へ伝える。`change` が誤りを投げれば、何も変えない。
  /// `id` に渡せるのは、受け付けていて、終わっていない実行（`runs` にあるもの）だけ。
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

  /// 当てはまる実行をすべて中断する。1 つの中断で、呼ばれた実行と呼んだ実行も終わることがあるので、複数の実行を中断するときに使う。
  public mutating func cancel(reason: String, where matches: (JobRun) -> Bool) {
    for index in runs.indices where matches(runs[index]) { runs[index].stop(reason: reason) }
    synchronize()
  }

  /// 残っている実行に、Orbe の終了をまたいだ印を付ける。
  public mutating func markCarriedOver() {
    for index in runs.indices { runs[index].isCarriedOver = true }
  }

  /// 終わった実行を、終わった順に取り出す。同時に終わった実行は、受け付けた順に並ぶ。
  public mutating func takeEnded() -> [JobRun] {
    defer { ended = [] }
    return ended
  }

  /// 中断を求めた実行の、まだ動いているステップ。まだ `call` していない `subjob` のステップも含む。呼ばれた実行が残っている `subjob` の
  /// ステップは、その実行と一緒に終わるので含まない。
  public var stepsToStop: [StepAddress] {
    let calling = Set(runs.compactMap(\.caller))
    return runs.filter(\.cancelRequested).flatMap { run in
      run.definition.steps.filter { run[$0.id].state.isActive }
        .map { StepAddress(run: run.id, step: $0.id) }
    }.filter { !calling.contains($0) }
  }

  /// 呼ばれた実行へ中断を、呼んだ実行へ終わりと確認待ちを伝え、終わった実行を取り除く。
  /// `recorded` は、ステップの終わりを記録しただけで、後続へ進めていない実行の番号。
  private mutating func synchronize(recorded: Set<Int> = []) {
    for index in runs.indices {
      guard let caller = runs[index].caller, let parent = self[caller.run], parent.cancelRequested
      else { continue }
      runs[index].stop(reason: parent.reason)
    }
    var recorded = recorded
    var newlyEnded: [JobRun] = []
    for index in runs.indices.reversed() {
      // 呼ばれた実行はすべて後ろにあるので、同時に終わったステップは、ここまでにすべて記録されている。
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

/// 始められずに待っている、実行かステップ。
public struct JobWait: Equatable, Sendable {
  public enum Cause: Equatable, Sendable {
    /// 同じジョブの、先に受け付けた実行。
    case previousRun
    /// 空いていないリソース。
    case resources(Set<String>)
  }

  public let run: UUID
  /// nil なら、始まる前の実行。
  public let step: String?
  public let cause: Cause
}

extension ActiveJobRuns {
  /// 待つ時間の上限を過ぎたものを、始められるかによらず失敗にしてから、今始められる実行とステップをすべて始め、始めたステップを返す。
  /// `capacities` には 1 以上の値を渡す。容量が 0 のリソースを求めるものは、待ち続ける。`capacities` に無いリソースの容量は 1。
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

  /// 待っている実行とステップ。始める優先順に並ぶ。
  public func waits(capacities: [String: Int]) -> [JobWait] {
    candidates(capacities).compactMap { candidate in
      candidate.cause.map {
        JobWait(run: runs[candidate.index].id, step: candidate.step, cause: $0)
      }
    }
  }

  /// 待つ時間の上限が、次に来る時刻。この時刻にも `startReady` を呼ぶ。
  public var nextWaitDeadline: Date? {
    runs.flatMap { run in
      let since = [run.stage.waitingSince] + run.steps.values.map(\.state.waitingSince)
      return since.compactMap { $0.flatMap(run.waitDeadline) }
    }.min()
  }

  /// 1 件ごとに空きを調べ直すと、多くの待ちの上限が一斉に来たときに、件数の 2 乗の時間がかかる。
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

  /// 始められなかったものに、待ち始めた時刻を記録する。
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
    /// nil なら、始まる前の実行。
    let step: String?
    /// 始められない理由。nil なら始められる。
    let cause: JobWait.Cause?
  }

  /// まだ始まっていない実行と、始める番が来たステップ。始める優先順に並ぶ。
  private func candidates(_ capacities: [String: Int]) -> [Candidate] {
    var begun: [JobKey: Int] = [:]
    for run in runs where run.caller == nil && !run.isWaiting { begun[run.job, default: 0] += 1 }
    let inUse = usage()
    func shortage(of resources: Set<String>, in pool: Holder?) -> JobWait.Cause? {
      let busy = resources.filter { name in
        // 確保した側が持つのは、どのリソースも 1 つ。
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
      // 同じジョブの実行は、受け付けた順に始める。
      let isBehind =
        run.caller == nil
        && (!waiting.insert(run.job).inserted
          || begun[run.job, default: 0] >= run.definition.concurrency.limit)
      let cause =
        isBehind ? .previousRun : shortage(of: run.definition.resources, in: pool(for: run))
      return [Candidate(index: index, step: nil, cause: cause)]
    }
  }

  /// 始める優先順に並べた、実行の番号。呼ばれた実行は、いちばん外側の呼んだ実行と同じ順位になる。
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
  /// `step` が nil なら、始まる前の実行が待ち始めた時刻。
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
  /// リソースを確保した側。`step` が nil なら、実行。
  private struct Holder: Hashable {
    let run: UUID
    let step: String?
  }

  /// 実行の分を、どこから確保するか。リソースを指定した、すぐ外側から。無ければ nil で、全体から。
  private func pool(for run: JobRun) -> Holder? {
    guard let caller = run.caller, let parent = self[caller.run] else { return nil }
    return parent.definition.step(caller.step).resources.isEmpty
      ? poolForSteps(of: parent) : Holder(run: parent.id, step: caller.step)
  }

  /// ステップの分を、どこから確保するか。
  private func poolForSteps(of run: JobRun) -> Holder? {
    run.definition.resources.isEmpty ? pool(for: run) : Holder(run: run.id, step: nil)
  }

  private func resources(of holder: Holder) -> Set<String> {
    guard let run = self[holder.run] else { return [] }
    return holder.step.map { run.definition.step($0).resources } ?? run.definition.resources
  }

  /// 確保した側ごとの、使っている数。実行とステップの状態から求める。別に記録すると、食い違いが起きる。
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
  /// 同時に動かす実行の数。
  var limit: Int {
    switch self {
    case .skip, .queue, .cancelPrevious: 1
    case .parallel(let limit): limit
    }
  }
}
