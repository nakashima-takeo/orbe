import Foundation

extension JobRun {
  public mutating func hold(_ id: String) throws(JobOperationError) {
    try setMark(.hold, id)
  }

  public mutating func skip(_ id: String) throws(JobOperationError) {
    try setMark(.skip, id)
  }

  /// 始まる前のステップに付けた指定を外す。
  public mutating func release(_ id: String) throws(JobOperationError) {
    guard try pending(id).mark != nil else {
      throw JobOperationError(reason: "step \"\(id)\" is not held, skipped or forced")
    }
    self[id].mark = nil
    settle()
  }

  /// 強制正常。始まる前のステップには、始める番が来たときに効く。終わったステップなら、その後続を未着手に戻して進め直す。
  /// 戻り値は、未着手に戻したステップ。
  @discardableResult
  public mutating func forceSucceed(_ id: String) throws(JobOperationError) -> [String] {
    let step = try known(id)
    guard step.state.isEnded else {
      try setMark(.succeed, id)
      return []
    }
    guard step.status != .succeeded else {
      throw JobOperationError(reason: "step \"\(id)\" has already succeeded")
    }
    try checkCanResume()
    var next = self
    let followers = followers(of: [id])
    try next.reset(followers)
    var result = step.state.result ?? .init(status: .succeeded)
    result.status = .succeeded
    next[id].state = .ended(result)
    next[id].reason = nil
    next[id].isForced = true
    next.resume(wasEnded: isEnded)
    self = next
    return inOrder(followers)
  }

  /// 途中からのやり直し。`given` のステップと、その後続を未着手に戻す。戻り値は、未着手に戻したステップ。
  /// `given` を省くと、失敗か中断で終わったすべてのステップから。`allowFailure` のステップの失敗は除くので、動かし直すなら `given` に渡す。
  @discardableResult
  public mutating func rerun(
    from given: Set<String>? = nil
  ) throws(JobOperationError) -> [String] {
    try checkCanResume()
    return try restart(from: given)
  }

  /// 呼ばれて終わった実行も受け付ける `rerun`。
  @discardableResult
  mutating func restart(from given: Set<String>?) throws(JobOperationError) -> [String] {
    let targets =
      given ?? Set(failedSteps + steps.filter(\.value.state.isCancelled).map(\.key))
    guard !targets.isEmpty else {
      throw JobOperationError(
        reason:
          "no step has been cancelled or has failed without allowFailure; give a step to rerun")
    }
    for id in targets.sorted() where try !known(id).state.isEnded {
      throw JobOperationError(reason: "step \"\(id)\" has not ended")
    }
    var next = self
    let followers = followers(of: targets)
    let affected = targets.union(followers)
    try next.reset(affected)
    if given != nil {
      for id in targets { next[id].mark = nil }
      for id in inOrder(targets) { try next.checkCanStart(definition.step(id)) }
    } else {
      for id in targets.subtracting(followers) { next[id].calledRun = self[id].calledRun }
    }
    next.resume(wasEnded: isEnded)
    self = next
    return inOrder(affected)
  }

  public mutating func cancel(reason: String? = nil) throws(JobOperationError) {
    guard !isEnded else { throw JobOperationError(reason: "the run has already ended") }
    stop(reason: reason)
  }

  mutating func stop(reason: String?) {
    guard !cancelRequested else { return }
    cancelRequested = true
    self.reason = reason
    cancelPendingSteps()
  }
}

extension JobRun {
  private func known(_ id: String) throws(JobOperationError) -> StepRun {
    guard let step = steps[id] else { throw JobOperationError(reason: "unknown step \"\(id)\"") }
    return step
  }

  private func pending(_ id: String) throws(JobOperationError) -> StepRun {
    let step = try known(id)
    guard step.state.isPending else {
      throw JobOperationError(reason: "step \"\(id)\" is \(step.status.rawValue)")
    }
    return step
  }

  private mutating func setMark(
    _ mark: StepRun.Mark, _ id: String
  ) throws(JobOperationError) {
    guard try pending(id).mark != mark else {
      throw JobOperationError(reason: "step \"\(id)\" is already set to \(mark.rawValue)")
    }
    self[id].mark = mark
    self[id].state = .planned
    settle()
  }

  private func inOrder(_ ids: Set<String>) -> [String] {
    definition.steps.map(\.id).filter(ids.contains)
  }

  /// `dependsOn` を逆にたどって届くステップ。
  private func followers(of ids: Set<String>) -> Set<String> {
    var found: Set<String> = []
    var latest = ids
    while !latest.isEmpty {
      let next = definition.steps.filter { !$0.dependsOn.isDisjoint(with: latest) }.map(\.id)
      latest = Set(next).subtracting(found)
      found.formUnion(latest)
    }
    return found
  }

  /// 未着手に戻す。始まる前に付けた指定は残す。外すと、スキップしたデプロイが、テストのやり直しで動き出す。
  private mutating func reset(_ ids: Set<String>) throws(JobOperationError) {
    if let active = inOrder(ids).first(where: { self[$0].state.isActive }) {
      throw JobOperationError(reason: "step \"\(active)\" is still running")
    }
    for id in ids { self[id] = StepRun(mark: self[id].mark) }
  }

  private func checkCanResume() throws(JobOperationError) {
    if isEnded {
      // 呼んだ側が、その結果を使って先へ進んでいる。
      guard caller == nil else {
        throw JobOperationError(
          reason:
            "the run was called by another run and has ended; rerun or force the calling step")
      }
    } else if cancelRequested {
      throw JobOperationError(reason: "the run is being cancelled")
    }
  }

  private func checkCanStart(_ step: JobStep) throws(JobOperationError) {
    let blocks: (StepRun.State) -> Bool
    switch turn(of: step) {
    case .ready, .notYet: return
    case .cancelled: blocks = \.isCancelled
    case .never: blocks = { !step.on.accepts($0) }
    }
    let blockers = step.dependsOn.sorted().filter { blocks(self[$0].state) }
      .map { "step \"\($0)\" is \(self[$0].status.rawValue)" }
    throw JobOperationError(
      reason: "step \"\(step.id)\" would not start because \(blockers.joined(separator: " and ")); "
        + "rerun or force a step before it")
  }

  /// 終わっていた実行は、受け付けからやり直す。順番とリソースを、終わったときに手放しているため。
  private mutating func resume(wasEnded: Bool) {
    if !steps.values.contains(where: \.state.isCancelled) { reason = nil }
    guard wasEnded else { return settle() }
    stage = .waiting(since: nil)
    cancelRequested = false
  }
}

extension JobRun {
  /// 続きから動く、前に呼んだ実行。キーは、呼ぶステップ。終わった実行では、呼ぶ側のやり直しで続きから動くときのもの。
  public var callsToContinue: [String: UUID] {
    var next = self
    if isEnded, (try? next.restart(from: nil)) == nil { return [:] }
    return next.steps.filter { !$0.value.state.isEnded }.compactMapValues(\.calledRun)
  }
}
