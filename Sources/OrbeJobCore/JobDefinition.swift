import Foundation

public struct JobDefinition: Equatable, Sendable {
  public let id: String
  public let name: String?
  public let description: String?
  public let params: [String: JobParameter]
  public let triggers: [JobTrigger]
  public let location: JobLocation?
  public let concurrency: JobConcurrency
  public let resources: Set<String>
  public let waitTimeoutSeconds: Int?
  public let notify: JobNotify
  public let harness: HarnessPolicies
  public let steps: [JobStep]
  let stepsInDependencyOrder: [JobStep]
  private let document: JSONValue
}

extension JobDefinition {
  public init(json: Data) throws(JobDefinitionError) { try self.init(JSONValue(definition: json)) }

  public init(_ document: JSONValue) throws(JobDefinitionError) {
    self = try readDocument(document, Self.read)
    let log = IssueLog()
    checkConsistency(log)
    try log.throwIfAny()
  }

  public var json: Data { Data(document.compactText.utf8) }

  public var allResources: Set<String> {
    steps.reduce(into: resources) { $0.formUnion($1.resources) }
  }

  private static func read(_ fields: FieldReader, document: JSONValue) -> JobDefinition? {
    let id = fields.required("id")?.identifier()
    let name = fields.optional("name")?.text()
    let description = fields.optional("description")?.text()
    let params = fields.optional("params")?.table(JobParameter.read) ?? [:]
    let triggers = fields.optional("triggers")?.elements()
    let location = fields.optional("location")?.object(JobLocation.read)
    let concurrency = fields.optional("concurrency")?.object(JobConcurrency.read) ?? .skip
    let resources = fields.optional("resources")?.set { $0.identifier() } ?? []
    let waitTimeout = fields.optional("waitTimeoutSeconds")?.seconds()
    let notify = fields.optional("notify")?.choice(JobNotify.self) ?? .onFailure
    let harness = fields.optional("harness")?.object(HarnessPolicies.read) ?? .inherited
    let steps = fields.required("steps")?.nonEmpty()?.elements()
    let readTriggers = (triggers ?? []).compactMap { $0.object(JobTrigger.read) }
    let readSteps = (steps ?? []).compactMap { $0.object(JobStep.read) }
    guard let id else { return nil }
    return JobDefinition(
      id: id, name: name, description: description, params: params, triggers: readTriggers,
      location: location, concurrency: concurrency, resources: resources,
      waitTimeoutSeconds: waitTimeout, notify: notify, harness: harness, steps: readSteps,
      stepsInDependencyOrder: inDependencyOrder(readSteps), document: document)
  }

  private static func inDependencyOrder(_ steps: [JobStep]) -> [JobStep] {
    var followers: [String: [Int]] = [:]
    for (index, step) in steps.enumerated() {
      for id in step.dependsOn { followers[id, default: []].append(index) }
    }
    var unplaced = steps.map(\.dependsOn.count)
    var result = steps.filter(\.dependsOn.isEmpty)
    var next = 0
    while next < result.count {
      for index in followers[result[next].id] ?? [] {
        unplaced[index] -= 1
        if unplaced[index] == 0 { result.append(steps[index]) }
      }
      next += 1
    }
    return result
  }

  public func step(_ id: String) -> JobStep {
    guard let step = steps.first(where: { $0.id == id }) else {
      preconditionFailure("定義に無いステップ: \(id)")
    }
    return step
  }

  public func resolveParams(
    _ given: [String: JSONValue]
  ) throws(JobDefinitionError) -> [String: JSONValue] {
    let log = IssueLog()
    for name in given.keys.sorted() where params[name] == nil {
      log.report(JSONCursor.join("params", name), "unknown param")
    }
    var result: [String: JSONValue] = [:]
    for (name, param) in params.sorted(by: { $0.key < $1.key }) {
      let place = JSONCursor.join("params", name)
      if let value = given[name] {
        do { result[name] = try param.accept(value) } catch { log.report(place, error.reason) }
      } else {
        result[name] = param.defaultValue
        if result[name] == nil { log.report(place, "required") }
      }
    }
    try log.throwIfAny()
    return result
  }
}

public struct JobParameter: Equatable, Sendable {
  public enum ValueType: String, CaseIterable, Sendable {
    case string, number, boolean, array, object
  }

  public let type: ValueType
  public let defaultValue: JSONValue?
  public let description: String?

  static func read(_ fields: FieldReader) -> JobParameter {
    let declared = fields.optional("type")
    let type = declared == nil ? .string : declared?.choice(ValueType.self)
    let given = fields.optional("default")
    let param = JobParameter(
      type: type ?? .string, defaultValue: given?.value,
      description: fields.optional("description")?.text())
    if let given {
      if type != nil, given.value.kind != param.kind {
        fields.log.report(given.place, param.mismatch(given.value))
      }
      if given.value.mentionsTemplate {
        fields.log.report(given.place, "{{...}} is not expanded here")
      }
    }
    return param
  }

  var kind: JSONValue.Kind {
    switch type {
    case .string: .string
    case .number: .number
    case .boolean: .boolean
    case .array: .array
    case .object: .object
    }
  }

  func accept(_ value: JSONValue) throws(ExpressionValueError) -> JSONValue {
    guard value.fits() else { throw .nestedTooDeep }
    switch value {
    case _ where value.kind == kind: return value
    case .string(let text):
      let read: JSONValue
      do { read = try JSONValue(json: Data(text.utf8)) } catch {
        throw ExpressionValueError(reason: "\(mismatch(value)) (\(error.reason))")
      }
      if read.kind == kind { return read }
    case .number, .bool, .array, .object:
      if type == .string { return .string(value.compactText) }
    case .null: break
    }
    throw ExpressionValueError(reason: mismatch(value))
  }

  private func mismatch(_ value: JSONValue) -> String {
    "expected \(type.rawValue) (the type of this param), got \(value.kind.rawValue)"
  }
}

extension JSONValue {
  fileprivate var mentionsTemplate: Bool {
    switch self {
    case .null, .bool, .number: false
    case .string(let text): JobTemplate.isEmbedded(in: text)
    case .array(let items): items.contains(where: \.mentionsTemplate)
    case .object(let fields):
      fields.contains { JobTemplate.isEmbedded(in: $0.key) || $0.value.mentionsTemplate }
    }
  }
}

public enum JobLocation: Equatable, Sendable {
  case workspace
  case worktree(base: String?, cleanup: Cleanup)

  public enum Cleanup: String, CaseIterable, Sendable {
    case removeOnSuccess, removeAlways, keep
  }

  static func read(_ fields: FieldReader) -> JobLocation? {
    fields.kind([
      "workspace": { _ in .workspace },
      "worktree": {
        .worktree(
          base: $0.optional("base")?.text(),
          cleanup: $0.optional("cleanup")?.choice() ?? .removeOnSuccess)
      },
    ])
  }
}

public enum JobConcurrency: Equatable, Sendable {
  case skip, queue, cancelPrevious
  case parallel(limit: Int)

  static func read(_ fields: FieldReader) -> JobConcurrency? {
    fields.kind([
      "skip": { _ in .skip },
      "queue": { _ in .queue },
      "cancelPrevious": { _ in .cancelPrevious },
      "parallel": { $0.required("limit")?.integer(in: 2...100).map { .parallel(limit: $0) } },
    ])
  }
}

public enum JobNotify: String, CaseIterable, Sendable {
  case onFailure
  case waitingOnly
  case always
  case none

  public enum Event: Sendable {
    case waitingInput, failed, succeeded, triggerStopped
  }

  public func includes(_ event: Event) -> Bool {
    switch (self, event) {
    case (_, .triggerStopped), (.always, _), (.onFailure, .waitingInput), (.onFailure, .failed),
      (.waitingOnly, .waitingInput):
      true
    case (.onFailure, .succeeded), (.waitingOnly, _), (.none, _): false
    }
  }
}

public struct HarnessPolicies: Equatable, Sendable {
  public let approval: Approval?
  public let interaction: Interaction?
  public let interactionTimeoutSeconds: Int?

  public enum Approval: String, CaseIterable, Sendable { case ask, auto, never }
  public enum Interaction: String, CaseIterable, Sendable { case wait, fail }

  static let inherited = HarnessPolicies(
    approval: nil, interaction: nil, interactionTimeoutSeconds: nil)

  static func read(_ fields: FieldReader) -> HarnessPolicies {
    let approval = fields.optional("approvalPolicy")?.choice(Approval.self)
    let interaction = fields.optional("interactionPolicy")?.choice(Interaction.self)
    let timeout = fields.optional("interactionTimeoutSeconds")?.seconds()
    return HarnessPolicies(
      approval: approval, interaction: interaction, interactionTimeoutSeconds: timeout)
  }
}
