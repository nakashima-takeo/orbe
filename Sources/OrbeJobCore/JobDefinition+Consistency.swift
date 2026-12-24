extension JobDefinition {
  /// 項目どうしの食い違いを調べる。形の誤りが無い定義だけに使う。形の誤りがあると、読めなかったステップへの参照まで誤りになる。
  func checkConsistency(_ log: IssueLog) {
    reportDuplicates(triggers.map(\.id), "triggers", log)
    reportDuplicates(steps.map(\.id), "steps", log)
    if !triggers.isEmpty {
      for name in params.keys.sorted() where params[name]?.defaultValue == nil {
        log.report(
          JSONCursor.join("params", name), "needs default (a trigger cannot give a value)")
      }
    }
    for (index, trigger) in triggers.enumerated() {
      guard case .event(let source, let gate) = trigger.source else { continue }
      let place = "triggers[\(index)]"
      let scope = ConditionScope(job: self, step: nil)
      for error in gate.when?.errors(in: scope) ?? [] { log.report("\(place).when", error) }
      guard case .watchCommand(let line, _, _, _) = source else { continue }
      for (field, reference) in line.references {
        log.report("\(place).\(field)", "\(reference.text) has no value before the job starts")
      }
    }
    if waitTimeoutSeconds != nil, concurrency == .skip, allResources.isEmpty,
      !triggers.contains(where: \.waitsForPreviousRun)
    {
      log.report(
        "waitTimeoutSeconds",
        "has no effect when concurrency is skip, there are no resources, "
          + "and no schedule trigger has the misfire catchUpAll (nothing waits)")
    }
    if harness != .inherited, !steps.contains(where: \.isHarness) {
      log.report("harness", "has no effect without a harness step")
    }
    StepCheck(self, log).run()
  }

  private func reportDuplicates(_ ids: [String], _ place: String, _ log: IssueLog) {
    var seen: Set<String> = []
    for (index, id) in ids.enumerated() where !seen.insert(id).inserted {
      log.report("\(place)[\(index)].id", "duplicate \"\(id)\"")
    }
  }
}

extension JobTrigger {
  fileprivate var waitsForPreviousRun: Bool {
    if case .schedule(let schedule) = source { schedule.misfire.waitsForPreviousRun } else { false }
  }
}

/// ステップのつながりと、ステップから参照するものの検査。
private struct StepCheck {
  private let job: JobDefinition
  private let log: IssueLog
  private let steps: [String: JobStep]
  /// ステップごとの、`dependsOn` を直接か間接にたどった先。
  private let predecessors: [String: Reachability<String>]

  init(_ job: JobDefinition, _ log: IssueLog) {
    self.job = job
    self.log = log
    let steps = Dictionary(job.steps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    self.steps = steps
    predecessors = steps.mapValues { step in
      Reachability(from: step.id) { steps[$0]?.dependsOn.sorted() ?? [] }
    }
  }

  func run() {
    reportCycles()
    for (index, step) in job.steps.enumerated() {
      let place = "steps[\(index)]"
      for id in step.dependsOn.sorted() where steps[id] == nil {
        log.report("\(place).dependsOn", "unknown step \"\(id)\"")
      }
      for (field, reference) in step.references {
        if let problem = problem(of: reference, in: step) {
          log.report("\(place).\(field)", problem)
        }
      }
      let scope = ConditionScope(job: job, step: step)
      for error in step.when?.errors(in: scope) ?? [] { log.report("\(place).when", error) }
      switch step.action {
      case .command(let command): check(command, of: step, place)
      case .harness(let harness): check(harness, of: step, place)
      case .subjob: break
      }
      let extra = step.resources.subtracting(job.resources)
      if !job.resources.isEmpty, !extra.isEmpty {
        log.report(
          "\(place).resources",
          "would wait for \(extra.quoted) while the job holds \(job.resources.quoted); "
            + "add it to the resources of the job")
      }
    }
  }

  private func reportCycles() {
    var reported: Set<String> = []
    for (index, step) in job.steps.enumerated() where !reported.contains(step.id) {
      guard let cycle = predecessors[step.id]?.cycle else { continue }
      reported.formUnion(cycle)
      log.report("steps[\(index)].dependsOn", "cycle: \(cycle.joined(separator: " -> "))")
    }
  }

  private func check(_ command: CommandStep, of step: JobStep, _ place: String) {
    guard let idle = command.idleTimeoutSeconds, let limit = step.timeLimitSeconds, idle >= limit
    else { return }
    log.report(
      "\(place).idleTimeoutSeconds",
      "has no effect unless it is shorter than timeoutSeconds "
        + (step.timeoutSeconds == nil ? "(\(limit) when omitted)" : "(\(limit))"))
  }

  private func check(_ harness: HarnessStep, of step: JobStep, _ place: String) {
    if let source = harness.continueFrom, let problem = problem(ofContinuing: source, in: step) {
      log.report("\(place).continueFrom", problem)
    }
    let policies = harness.policies
    if policies.interactionTimeoutSeconds != nil, policies.interaction == nil,
      job.harness.interaction == .fail
    {
      log.report(
        "\(place).interactionTimeoutSeconds",
        "has no effect when interactionPolicy is fail (set by harness of the job)")
    }
  }

  private func problem(ofContinuing source: String, in step: JobStep) -> String? {
    if let problem = orderProblem(of: source, in: step) { return problem }
    return steps[source]?.isHarness == true ? nil : "\"\(source)\" is not a harness step"
  }

  private func problem(of reference: JobReference, in step: JobStep) -> String? {
    switch reference {
    case .param(let name, let keys):
      guard let param = job.params[name] else { return "unknown param \"\(name)\"" }
      return keys.isEmpty || param.type == .object || param.type == .array
        ? nil : "params.\(name) has no fields (it is \(param.type.rawValue))"
    case .step(let id, let field):
      if let problem = orderProblem(of: id, in: step) { return problem }
      switch (steps[id]?.action, field) {
      case (.harness, .exitCode): return "a harness step has no exitCode"
      case (.subjob, .exitCode), (.subjob, .output), (.subjob, .json):
        return "a subjob step has only status"
      default: return nil
      }
    case .triggerID, .triggerKind, .payload, .artifacts: return nil
    }
  }

  /// 待っていないステップの結果は、実行のたびに、あったり無かったりする。
  private func orderProblem(of id: String, in step: JobStep) -> String? {
    if steps[id] == nil { return "unknown step \"\(id)\"" }
    if id == step.id { return "a step cannot use its own result" }
    return predecessors[step.id]?.contains(id) == true
      ? nil : "step \"\(id)\" may not have finished; add it to dependsOn"
  }
}

extension JobStep {
  fileprivate var isHarness: Bool {
    if case .harness = action { true } else { false }
  }

  /// 参照と、それを書いた項目。
  fileprivate var references: [(field: String, reference: JobReference)] {
    let conditions = (when?.references ?? []).map { (field: "when", reference: $0) }
    switch action {
    case .command(let command): return conditions + command.commandLine.references
    case .harness(let harness): return conditions + harness.prompt.references.map { ("prompt", $0) }
    case .subjob(_, let params):
      return conditions
        + params.sorted { $0.key < $1.key }.flatMap { name, value in
          value.references.map { (JSONCursor.join("params", name), $0) }
        }
    }
  }
}

extension Set<String> {
  var quoted: String { sorted().map { "\"\($0)\"" }.joined(separator: ", ") }
}

// MARK: - 条件式の、値の種類と範囲

/// 条件式を書いた場所。
private struct ConditionScope {
  let job: JobDefinition
  /// nil なら、きっかけの `when`。
  let step: JobStep?

  /// 参照の値の種類。実行するまで分からなければ nil。
  func kind(of reference: JobReference) -> JSONValue.Kind? {
    switch reference {
    case .step(_, .status), .step(_, .output), .triggerID, .triggerKind, .artifacts: .string
    case .step(_, .exitCode): .number
    case .param(let name, []): job.params[name]?.kind
    case .step(_, .json), .param, .payload: nil
    }
  }

  /// 参照が取りうる値。決まっていなければ nil。
  func possibleValues(of reference: JobReference) -> Set<String>? {
    switch reference {
    case .step(_, .status): Set(StepOutcome.allCases.map(\.rawValue))
    case .triggerID: Set(job.triggers.map(\.id) + [""])
    case .triggerKind: Set(TriggerKind.allCases.map(\.rawValue))
    case .step, .param, .payload, .artifacts: nil
    }
  }

  /// 必ず終わっている先行ステップの、取りうる状態。まだ終わっていないことがある先行ステップ（間接のものと、`any` で 2 つ以上を待つときのもの）は
  /// nil。
  func settledOutcomes(of id: String) -> [StepOutcome]? {
    guard let step, step.dependsOn.contains(id) else { return nil }
    switch (step.join, step.on) {
    case (.allSettled, _): return StepOutcome.allCases
    case (.any, _) where step.dependsOn.count > 1: return nil
    case (_, .succeeded): return [.succeeded]
    case (_, .failed): return [.failed]
    case (_, .any): return [.succeeded, .failed]
    }
  }

  /// 参照の値として、ありうるもの。絞り込むのは、先行ステップの状態だけ。
  func range(of reference: JobReference) -> PossibleValues {
    guard case .step(let id, .status) = reference else { return .anything }
    let settled = settledOutcomes(of: id)
    let values = (settled ?? StepOutcome.allCases).map { JSONValue.string($0.rawValue) }
    return PossibleValues(values: Set(values), canBeMissing: settled == nil)
  }
}

extension JobExpression {
  /// 種類の合わない書き方と、成り立つことの無い条件。成り立たない条件を書いたステップは、スキップされ続ける。
  fileprivate func errors(in scope: ConditionScope) -> [String] {
    let errors = root.conditionErrors(in: scope)
    return errors.isEmpty && !canBeTrue(scope.range) ? [neverTrue(in: scope)] : errors
  }

  /// 直し方は、書き手が何を待つつもりだったかで変わる。1 つに決めず、`on` と `join` で状態がどう変わるかを示す。
  private func neverTrue(in scope: ConditionScope) -> String {
    let ids = references.compactMap { reference -> String? in
      if case .step(let id, .status) = reference { id } else { nil }
    }
    let states = Set(ids).sorted().compactMap { id in
      scope.settledOutcomes(of: id).map {
        "steps.\(id).status is \($0.map(\.rawValue).joined(separator: " or "))"
      }
    }
    guard !states.isEmpty else { return "is never true" }
    let reason = "is never true (\(states.joined(separator: ", ")) when this step starts)"
    guard scope.step?.join != .allSettled else { return reason }
    return reason + ". The statuses of all steps in dependsOn are failed with \"on\": \"failed\", "
      + "succeeded or failed with \"on\": \"any\", and can also be skipped with "
      + "\"join\": \"allSettled\" (without on)"
  }
}

extension JobExpression.Node {
  private func kind(in scope: ConditionScope) -> JSONValue.Kind? {
    switch self {
    case .literal(let value): return value.kind
    case .list: return .array
    case .not, .and, .or, .compare, .contains: return .boolean
    case .fallback(let a, let b):
      let kind = a.kind(in: scope)
      return b.kind(in: scope) == kind ? kind : nil
    case .reference(let reference): return scope.kind(of: reference)
    }
  }

  /// 真か偽でなければならない場所に書いた式の誤り。
  fileprivate func conditionErrors(in scope: ConditionScope) -> [String] {
    var errors = errors(in: scope)
    if let kind = kind(in: scope), kind != .boolean {
      errors.append(ExpressionValueError.notCondition(kind).reason)
    }
    return errors
  }

  private func errors(in scope: ConditionScope) -> [String] {
    switch self {
    case .literal, .reference: []
    case .list(let nodes): Self.nullErrors(nodes) + nodes.flatMap { $0.errors(in: scope) }
    case .not(let node): node.conditionErrors(in: scope)
    case .and(let nodes), .or(let nodes): nodes.flatMap { $0.conditionErrors(in: scope) }
    case .fallback(let a, let b): a.errors(in: scope) + b.errors(in: scope)
    case .compare(let comparison, let a, let b):
      a.errors(in: scope) + b.errors(in: scope) + Self.compareErrors(comparison, a, b, scope)
    case .contains(let whole, let part):
      whole.errors(in: scope) + part.errors(in: scope) + Self.containsErrors(whole, part, scope)
    }
  }

  private static func nullErrors(_ nodes: [Self]) -> [String] {
    nodes.contains(.literal(.null)) ? ["null can be used only with ==, != and ??"] : []
  }

  private static func compareErrors(
    _ comparison: JobExpression.Comparison, _ a: Self, _ b: Self, _ scope: ConditionScope
  ) -> [String] {
    let isEquality = comparison == .equal || comparison == .notEqual
    let nulls = nullErrors([a, b])
    guard nulls.isEmpty else { return isEquality ? [] : nulls }
    let kinds = [a, b].map { $0.kind(in: scope) }
    let known = Set(kinds.compactMap { $0 })
    guard known.count <= 1, isEquality || known.isSubset(of: [.number, .string]) else {
      let names = kinds.map { $0?.rawValue ?? "a value" }
      return ["cannot use \(comparison.rawValue) between \(names.joined(separator: " and "))"]
    }
    return impossibleValues(a, b, scope) + impossibleValues(b, a, scope)
  }

  private static func containsErrors(
    _ whole: Self, _ part: Self, _ scope: ConditionScope
  ) -> [String] {
    let nulls = nullErrors([whole, part])
    guard nulls.isEmpty else { return nulls }
    let kind = part.kind(in: scope)
    if case .list(let nodes) = whole {
      let other = nodes.lazy.compactMap { $0.kind(in: scope) }.first { $0 != .null && $0 != kind }
      if let kind, let other {
        return [
          ExpressionValueError.neverContains("an array that has \(other.rawValue)", kind).reason
        ]
      }
      return nodes.flatMap {
        impossibleValues(part, $0, scope) + impossibleValues($0, part, scope)
      }
    }
    switch whole.kind(in: scope) {
    case nil, .array: return []
    case .string:
      guard let kind, kind != .string else { return [] }
      return [ExpressionValueError.neverContains("string", kind).reason]
    case let other?: return [ExpressionValueError.notSearchable(other).reason]
    }
  }

  /// 取りうる値に含まれない値との比較。`steps.a.status == 'success'` のような綴り違いは、誤りにしないと、成り立たない条件として残り続ける。
  private static func impossibleValues(
    _ node: Self, _ other: Self, _ scope: ConditionScope
  ) -> [String] {
    let references = node.references.map(\.text)
    guard !references.isEmpty, case .literal(.string(let text)) = other,
      let possible = node.possibleTexts(in: scope), !possible.contains(text)
    else { return [] }
    return [
      "\(references.joined(separator: " ?? ")) is never \"\(text)\" "
        + "(possible values: \(possible.quoted))"
    ]
  }

  /// 式の値として、ありうる文字列。決まっていなければ nil。
  private func possibleTexts(in scope: ConditionScope) -> Set<String>? {
    switch self {
    case .literal(.string(let text)): return [text]
    case .literal: return []
    case .reference(let reference): return scope.possibleValues(of: reference)
    case .fallback(let first, let second):
      guard let first = first.possibleTexts(in: scope) else { return nil }
      return second.possibleTexts(in: scope)?.union(first)
    case .list, .not, .and, .or, .compare, .contains: return nil
    }
  }
}
