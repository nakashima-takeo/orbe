import Foundation
import OrbeJobCore

/// できごとで起動するきっかけ。
struct EventTrigger {
  let address: TriggerAddress
  let definition: JobDefinition
  let rules: EventRules
  var state: EventTriggerState
  /// Orbe を起動してから、比べる元の結果より後に、ジョブの実行があった。次に見つかる変化は、その実行によるものかもしれない。
  /// 前の Orbe が動いていた間の実行は含めない。含めると、`skip` のジョブが、Orbe を終了していた間のほかの人の変更まで見送る。
  var hadRun = false
  /// 監視コマンドを前に動かし始めてから、ジョブの実行があった。終わった直後に、もう一度動かす。真なら `hadRun` も真。
  var needsCheckAfterRun = false
  /// 監視コマンドの結果を保存できなかったので、やり直す時刻。
  var checkRetryAt: Date?
  /// 最後に知らせた理由。同じ理由が続く間は、もう一度知らせない。
  var reported: [TriggerProblem.Kind: String] = [:]

  /// ジョブの実行がある。
  mutating func noteRun() {
    hadRun = true
    needsCheckAfterRun = true
  }

  /// 監視コマンドの結果が、比べる元になった。動かし始めた後の実行だけが、比べる元より後になる。
  mutating func renewBasis() { hadRun = needsCheckAfterRun }

  /// `started` で始めた監視コマンドの結果を使えなかった。終わった直後の 1 回だったなら、もう一度動かす。
  mutating func repeatCheck(startedAs started: EventTrigger) {
    if hadRun, started.needsCheckAfterRun { needsCheckAfterRun = true }
  }

  /// 実行があったことを、`previous` から引き継ぐ。
  mutating func inheritRun(from previous: EventTrigger) {
    hadRun = previous.hadRun
    needsCheckAfterRun = previous.needsCheckAfterRun
  }
}

/// 利用者に知らせる、きっかけの問題。
struct TriggerProblem: Equatable {
  enum Kind: Hashable {
    /// 起動を繰り返しすぎたので止めた。利用者が再開するまで起動しない。
    case stopped
    /// `when` の誤り。
    case condition
    /// 監視コマンドの失敗が続き、変化を確かめられない。
    case check
  }

  let trigger: TriggerAddress
  let jobName: String
  let kind: Kind
  let reason: String
}

/// できごとを受け付けた結果。
enum EventOutcome: Equatable {
  /// 起動した。値は実行の ID。順番待ちを含む。
  case accepted(UUID)
  /// まとめて起動するために待っている。
  case pending
  /// 多重起動の指定で見送った。値は、見送りを残した実行の ID。
  case skipped(UUID)
  /// 時間帯の外か、休業日。
  case closed
  case notMatched
  /// 起動を繰り返しすぎたので、止めてある。
  case stopped(reason: String)
  /// `when` の誤り。`run` は、見送りを残した実行の ID。
  case failed(run: UUID, reason: String)
}

/// イベントを受け取ったきっかけと、その結果。
struct EmittedEvent: Equatable {
  let trigger: TriggerAddress
  let outcome: EventOutcome
}

/// できごとによる起動。絞り方・間引き・停止の判断は、`EventTriggerState` が持つ。
extension JobRunner {
  /// ワークスペースのジョブへイベントを送り、受け取ったきっかけごとの結果を返す。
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

  /// 終わった実行を取り出し、その完了で起動する実行を受け付ける。
  func takeEndedRuns(
    from runs: inout ActiveJobRuns, _ changes: inout JobStateChanges
  ) throws -> [JobRun] {
    // 終わった後に強制正常で成功に変わった実行は、`changes.runs` にだけある。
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

  /// 今起きたイベントか、ほかのジョブの完了を受け付ける。
  private func accept(
    _ payload: JSONValue, at address: TriggerAddress, asOf time: Date,
    in runs: inout ActiveJobRuns, _ changes: inout JobStateChanges
  ) throws -> EventOutcome {
    let event = TriggerEvent(
      at: time, payload: payload, isDuringRun: runs.hasRun(of: address.job))
    return try accept(event, at: address, asOf: time, in: &runs, &changes)
  }

  /// できごとを受け付け、起動する時刻が来ていれば起動する。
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
      // 監視コマンドの変化は、実行が終わった後に起きたものも、ジョブ自身によるものと見分けられない。
      let reason =
        trigger.rules.trigger.kind == .watchCommand
        ? "the change may have been made by the job's own run"
        : "occurred before the previous run ended"
      runs.dismiss(run, reason: reason)
      changes.runs.append(run)
      return .skipped(run.id)
    }
  }

  /// 待っているできごとで起動する。起動する時刻が来ていなければ nil。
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

  /// `when` の誤りで起動しなかったことを、付帯情報とともに残す。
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
  /// 起動する時刻の来た、待っているできごとで起動する。保存できなければ、何も変えない。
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

  /// 待っているできごとで、次に起動する時刻。
  func nextEventLaunch(after time: Date) -> Date? {
    eventTriggers.values.compactMap { $0.state.nextLaunch(by: $0.rules, now: time) }.min()
  }

  /// ジョブの、できごとで起動するきっかけの ID ごとの状態。
  func eventStates(of job: JobKey) throws -> [String: EventTriggerState] {
    try requireReady()
    return try store.eventStates(of: job)
  }

  /// 待っているできごとで起動する時刻。
  func nextLaunch(of address: TriggerAddress) -> Date? {
    eventTriggers[address].flatMap { $0.state.nextLaunch(by: $0.rules, now: currentTime()) }
  }

  /// きっかけの表を、DB から作り直す。状態を捨てる決まりを DB の書き換えだけに持たせるため、変わった所だけを直すことはしない。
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

/// 知らせる問題。
extension JobRunner {
  /// 止めたことは、保存してから知らせる。
  func reportStop(of address: TriggerAddress) {
    if let stop = eventTriggers[address]?.state.stop {
      report(.stopped, stop.reason, of: address)
    } else {
      clearReport(.stopped, of: address)
    }
  }

  /// 同じ問題は、1 回だけ知らせる。`reason` に毎回変わる値を添えるときは、同じ問題かを見分ける理由を `cause` に渡す。
  func report(
    _ kind: TriggerProblem.Kind, _ reason: String, cause: String? = nil, of address: TriggerAddress
  ) {
    let cause = cause ?? reason
    guard let trigger = eventTriggers[address], trigger.reported[kind] != cause else { return }
    eventTriggers[address]?.reported[kind] = cause
    let problem = TriggerProblem(
      trigger: address, jobName: trigger.definition.name ?? address.job.id, kind: kind,
      reason: reason)
    NSLog("%@", "[jobs] trigger problem: \(problem)")
  }

  /// 問題が無くなった。次に起きたら、同じ理由でも知らせる。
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
