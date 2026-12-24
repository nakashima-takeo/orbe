import Foundation
import OrbeJobCore

/// 参照するジョブの範囲。
enum JobScope: Equatable {
  case all
  case workspace(UUID)
  case job(JobKey)
}

/// 指定したワークスペースが無い。
struct JobWorkspaceMissing: Error, Equatable {}

/// ジョブを登録した結果。
struct JobRegistration: Equatable {
  let version: Int
  /// 無効のジョブは、書き換えても無効のまま。
  let isEnabled: Bool
  /// 止めたままのきっかけの ID。
  let stoppedTriggers: [String]
  let warnings: [JobDefinitionIssue]
}

/// ジョブを登録せずに確かめた結果。
struct JobDryRun {
  /// 定義を読めなければ nil。
  let definition: JobDefinition?
  /// 同じ ID のジョブの、今の版。
  let currentVersion: Int?
  /// 登録した後に有効か。定義を読めなければ nil。
  let isEnabled: Bool?
  /// 登録した後も止めたままになる、きっかけの ID。
  let stoppedTriggers: [String]
  let check: JobDefinitionCheck
  /// 誤りがあれば空。
  let plannedRuns: PlannedRunList
}

/// 定義と、登録済みのものとの照らし合わせ。
struct JobDefinitionCheck: Equatable {
  /// 1 つでもあれば、登録できない。
  let issues: [JobDefinitionIssue]
  /// 登録は妨げない。
  let warnings: [JobDefinitionIssue]
}

/// 登録したものの参照。
extension JobRunner {
  func hasWorkspace(_ id: UUID) -> Bool { workspaceFolder(id) != nil }

  func requireWorkspace(_ id: UUID) throws {
    guard hasWorkspace(id) else { throw JobWorkspaceMissing() }
  }

  func calendars() throws -> [StoredCalendar] {
    try requireReady()
    return try store.calendars()
  }

  func resources() throws -> [StoredResource] {
    try requireReady()
    return try store.resources()
  }

  /// 無くなったワークスペースも、ジョブが残っていれば指定できる。
  func jobs(in scope: JobScope) throws -> [StoredJob] {
    try requireReady()
    switch scope {
    case .all: return try store.jobs()
    case .workspace(let id):
      let jobs = try store.jobs().filter { $0.key.workspace == id }
      if jobs.isEmpty { try requireWorkspace(id) }
      return jobs
    case .job(let key):
      guard let job = try store.job(key) else { throw JobStoreError.notFound }
      return [job]
    }
  }
}

/// 登録の検査。
extension JobRunner {
  /// `definitions` を、ほかの `calendars`・`resources` とともに登録した後の全体と照らし合わせる。結果は、渡した順に並ぶ。
  func check(
    _ definitions: [JobDefinition], in workspace: UUID, with calendars: [String] = [],
    _ resources: [String] = []
  ) throws -> [JobDefinitionCheck] {
    let keyed = definitions.map { (JobKey(workspace: workspace, id: $0.id), $0) }
    let graph = try graph(
      adding: Dictionary(uniqueKeysWithValues: keyed), calendars: calendars, resources: resources)
    let extensions = missingExtensions(of: definitions, in: workspace)
    return zip(keyed, extensions).map { job, missing in
      JobDefinitionCheck(
        issues: graph.issues(of: job.0), warnings: graph.warnings(of: job.0) + missing)
    }
  }

  /// `jobs`・`calendars`・`resources` を登録した後の全体。
  /// 読めない定義は含めない。読めないジョブは起動せず、直すときの登録で改めて調べる。
  func graph(
    adding jobs: [JobKey: JobDefinition] = [:], calendars: [String] = [], resources: [String] = []
  ) throws -> JobGraph {
    var all = jobs
    for job in try store.jobs() where all[job.key] == nil {
      all[job.key] = try? job.definition.get()
    }
    return JobGraph(
      all, calendars: Set(try store.calendars().map(\.id) + calendars),
      resources: Set(try store.resources().map(\.name) + resources),
      workspaces: Set(all.values.flatMap(\.watchedWorkspaces).filter(hasWorkspace)))
  }

  /// 見つからないロールとスキルを、定義ごとに返す。フォルダの中身で変わり、誤りにすると同じ定義がブランチの切り替えで登録できなく
  /// なるので、誤りにはしない。
  private func missingExtensions(
    of definitions: [JobDefinition], in workspace: UUID
  ) -> [[JobDefinitionIssue]] {
    let uses = definitions.map(\.extensionUses)
    // フォルダを読むので、使う定義があるときだけ求める。
    guard uses.contains(where: { !$0.isEmpty }), let catalog = extensionCatalog(workspace) else {
      return definitions.map { _ in [] }
    }
    return uses.map { uses in
      uses.flatMap { use in
        [
          use.harness.role.flatMap { catalog.resolveRoleForStart(name: $0).unavailableReason }
            .map { JobDefinitionIssue(place: "\(use.place).role", reason: $0) },
          use.harness.skill.flatMap { catalog.resolveSkill(name: $0).unavailableReason }
            .map { JobDefinitionIssue(place: "\(use.place).skill", reason: $0) },
        ].compactMap(\.self)
      }
    }
  }

  /// 消すと、使っていたジョブは、次の登録も通らなくなる。
  func requireUnused(_ kind: String, by users: [JobGraph.User]) throws {
    guard !users.isEmpty else { return }
    let lines = users.map {
      "job \"\($0.job.id)\" in workspace \($0.job.workspace.uuidString): \($0.place)"
    }
    throw JobOperationError(reason: (["the \(kind) is in use"] + lines).joined(separator: "\n"))
  }

  /// `current` を `definition` に書き換えても、止めたままのきっかけ。内容を変えたきっかけは、登録で始め直す。
  func stoppedTriggers(
    of definition: JobDefinition, replacing current: StoredJob?
  ) throws -> [String] {
    guard let current, let previous = try? current.definition.get() else { return [] }
    let states = try store.eventStates(of: current.key)
    return definition.triggers.filter {
      previous.triggers.contains($0) && states[$0.id]?.stop != nil
    }.map(\.id)
  }

  /// `document` は、検査を通っていない定義。
  func dryRun(
    _ document: JSONValue, in workspace: UUID, within period: TimeInterval, limit: Int
  ) throws -> JobDryRun {
    try requireReady()
    try requireWorkspace(workspace)
    let time = currentTime()
    let list = { PlannedRunList(of: $0, at: time, within: period, limit: limit) }
    let definition: JobDefinition
    do { definition = try JobDefinition(document) } catch {
      return JobDryRun(
        definition: nil, currentVersion: nil, isEnabled: nil, stoppedTriggers: [],
        check: JobDefinitionCheck(issues: error.issues, warnings: []), plannedRuns: list([]))
    }
    let key = JobKey(workspace: workspace, id: definition.id)
    let check = try check([definition], in: workspace)[0]
    let current = try store.job(key)
    return JobDryRun(
      definition: definition, currentVersion: current?.version,
      isEnabled: current?.isEnabled ?? true,
      stoppedTriggers: try stoppedTriggers(of: definition, replacing: current), check: check,
      plannedRuns: list(
        check.issues.isEmpty ? try schedules(of: definition, key, asOf: time) : []))
  }
}

/// 排他リソースの登録。
extension JobRunner {
  func setResource(_ resource: JobResource, basedOn version: Int?) throws -> Int {
    try changeCapacities {
      try store.setResource(resource.name, capacity: resource.capacity, basedOn: version)
    }
  }

  func deleteResource(_ name: String) throws -> Bool {
    try changeCapacities { try store.deleteResource(name) }
  }

  /// 容量が増えると、空きを待っているステップを始められることがある。
  private func changeCapacities<T>(_ write: () throws -> T) throws -> T {
    try prepareForOperation(at: currentTime())
    let result = try write()
    advance()
    return result
  }
}

extension JobDefinition {
  /// ロールかスキルを指定したステップ。
  fileprivate var extensionUses: [(place: String, harness: HarnessStep)] {
    steps.enumerated().compactMap { index, step in
      guard case .harness(let harness) = step.action, harness.role != nil || harness.skill != nil
      else { return nil }
      return ("steps[\(index)]", harness)
    }
  }
}

extension HarnessExtensionResolution {
  fileprivate var unavailableReason: String? {
    if case .unavailable(let reason) = self { reason } else { nil }
  }
}
