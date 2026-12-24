import Foundation

/// 条件式と `{{...}}` が指す値。
enum JobReference: Hashable, Sendable {
  case step(String, StepField)
  /// 並びは、値の中をたどるキー。
  case param(String, [Key])
  case triggerID
  case triggerKind
  case payload([Key])
  case artifacts

  enum StepField: Hashable, Sendable {
    case status, exitCode, output
    case json([Key])
  }

  enum Key: Hashable, Sendable {
    case field(String)
    case index(Int)
  }
}

extension JobReference {
  /// 式に書く形。
  var text: String {
    switch self {
    case .step(let id, .status): "steps.\(id).status"
    case .step(let id, .exitCode): "steps.\(id).exitCode"
    case .step(let id, .output): "steps.\(id).output"
    case .step(let id, .json(let keys)): Self.path("steps.\(id).json", keys)
    case .param(let name, let keys): Self.path(JSONCursor.join("params", name), keys)
    case .triggerID: "trigger.id"
    case .triggerKind: "trigger.kind"
    case .payload(let keys): Self.path("trigger.payload", keys)
    case .artifacts: "run.artifacts"
    }
  }

  private static func path(_ root: String, _ keys: [Key]) -> String {
    keys.reduce(root) { path, key in
      switch key {
      case .field(let name): JSONCursor.join(path, name)
      case .index(let index): "\(path)[\(index)]"
      }
    }
  }
}

/// ステップの終わり方。
public enum StepOutcome: String, CaseIterable, Sendable {
  case succeeded, failed, skipped
}

/// 実行を始めたもの。
public enum TriggerKind: String, CaseIterable, Sendable {
  case schedule, fileWatch, watchCommand, customEvent, jobCompleted
  /// きっかけによらない起動。
  case manual, subjob
}

/// 参照が指す値の一式。始めるステップごとに、その時点の値を渡す。
public struct JobValues: Equatable, Sendable {
  public struct StepResult: Equatable, Sendable {
    public var status: StepOutcome
    public var exitCode: Int?
    public var output: String?
    public var json: JSONValue?
    /// ステップが使った会話。`continueFrom` のステップが続ける。条件式と `{{...}}` からは指せない。
    public var conversation: UUID?

    public init(
      status: StepOutcome, exitCode: Int? = nil, output: String? = nil, json: JSONValue? = nil,
      conversation: UUID? = nil
    ) {
      self.status = status
      self.exitCode = exitCode
      self.output = output
      self.json = json
      self.conversation = conversation
    }
  }

  public var params: [String: JSONValue]
  /// 終わったステップの結果。
  public var steps: [String: StepResult]
  /// 手動と `subjob` の起動では空文字。
  public var triggerID: String
  public var triggerKind: TriggerKind
  public var payload: JSONValue?
  /// 実行ごとの成果物フォルダのパス。
  public var artifacts: String?

  public init(
    params: [String: JSONValue] = [:], steps: [String: StepResult] = [:], triggerID: String = "",
    triggerKind: TriggerKind, payload: JSONValue? = nil, artifacts: String? = nil
  ) {
    self.params = params
    self.steps = steps
    self.triggerID = triggerID
    self.triggerKind = triggerKind
    self.payload = payload
    self.artifacts = artifacts
  }

  /// 指す先が無いものと、JSON の `null` は、どちらも nil。
  func value(_ reference: JobReference) -> JSONValue? {
    let value: JSONValue? =
      switch reference {
      case .step(let id, .status): steps[id].map { .string($0.status.rawValue) }
      case .step(let id, .exitCode): steps[id]?.exitCode.map { .number(Decimal($0)) }
      case .step(let id, .output): steps[id]?.output.map { .string($0) }
      case .step(let id, .json(let keys)): steps[id]?.json?.descend(keys)
      case .param(let name, let keys): params[name]?.descend(keys)
      case .triggerID: .string(triggerID)
      case .triggerKind: .string(triggerKind.rawValue)
      case .payload(let keys): payload?.descend(keys)
      case .artifacts: artifacts.map { .string($0) }
      }
    return value == .null ? nil : value
  }
}

extension JSONValue {
  fileprivate func descend(_ keys: [JobReference.Key]) -> JSONValue? {
    var value = self
    for key in keys {
      switch (value, key) {
      case (.object(let fields), .field(let name)):
        guard let field = fields[name] else { return nil }
        value = field
      case (.array(let items), .index(let index)) where items.indices.contains(index):
        value = items[index]
      default: return nil
      }
    }
    return value
  }
}
