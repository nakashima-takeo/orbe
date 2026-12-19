import Foundation

struct HarnessSkillInput: Equatable, Sendable {
  let skill: String
  let args: String?
}

struct HarnessAgentInput: Equatable, Sendable {
  let prompt: String
  let role: String?
  let cli: HarnessAgentKind?
  let model: String?
  let skill: String?
  let group: String?
  let resume: String?
}

struct HarnessAskParentInput: Equatable, Sendable {
  let question: String
}

struct HarnessListModelsInput: Equatable, Sendable {
  let cli: HarnessAgentKind?
  let refresh: Bool
}

struct HarnessUserQuestionOption: Codable, Equatable, Sendable {
  let label: String
  let description: String
}

struct HarnessUserQuestion: Codable, Equatable, Sendable {
  let question: String
  let header: String
  let options: [HarnessUserQuestionOption]
  let multiSelect: Bool
}

struct HarnessAskUserInput: Equatable, Sendable {
  let questions: [HarnessUserQuestion]
}

/// 親セッションは 5 ツールを常時公開する。子セッションは役割の許可が空の `Skill` / `Agent` と、ネスト深さの上限に
/// 達したセッションの `Agent` を登録しない（`ListModels` は `Agent` と常に対で公開する）。
enum HarnessToolExposure {
  typealias SkillHandler = (HarnessSkillInput) async throws -> String
  typealias AgentHandler = (HarnessAgentInput) async throws -> String
  typealias ListModelsHandler = (HarnessListModelsInput) async throws -> String
  typealias AskParentHandler = (HarnessAskParentInput) async throws -> String
  typealias AskUserHandler = (HarnessAskUserInput) async throws -> String

  case root(
    skill: SkillHandler,
    agent: AgentHandler,
    listModels: ListModelsHandler,
    askParent: AskParentHandler,
    askUser: AskUserHandler
  )
  case child(
    skill: SkillHandler?,
    agent: (AgentHandler, ListModelsHandler)?,
    askParent: AskParentHandler,
    askUser: AskUserHandler
  )
}

struct HarnessMCPValidationError: Error {
  let message: String
}

struct HarnessMCPToolRegistry {
  typealias Invocation = () async throws -> String

  enum PreparedCall {
    case invoke(Invocation)
    case protocolError(String)
    case toolError(String)
  }

  static let listModelsToolName = "ListModels"

  let toolDefinitions: [HarnessJSONValue]
  let toolNames: [String]
  /// 公開中の全ツール（自動許可の対象）。
  let toolNameSet: Set<String>
  /// 専用の確定エントリを持ち、通常のツール履歴へ記録しないツール（`ListModels` は通常どおり記録する）。
  let transcriptExcludedToolNameSet: Set<String>
  private let skill: HarnessToolExposure.SkillHandler?
  private let agent: HarnessToolExposure.AgentHandler?
  private let listModels: HarnessToolExposure.ListModelsHandler?
  private let askParent: HarnessToolExposure.AskParentHandler
  private let askUser: HarnessToolExposure.AskUserHandler

  init(exposure: HarnessToolExposure) {
    switch exposure {
    case .root(let skill, let agent, let listModels, let askParent, let askUser):
      self.skill = skill
      self.agent = agent
      self.listModels = listModels
      self.askParent = askParent
      self.askUser = askUser
    case .child(let skill, let agent, let askParent, let askUser):
      self.skill = skill
      self.agent = agent?.0
      self.listModels = agent?.1
      self.askParent = askParent
      self.askUser = askUser
    }

    var defs: [HarnessJSONValue] = []
    var names: [String] = []
    if self.skill != nil {
      defs.append(Self.skillDefinition)
      names.append("Skill")
    }
    if self.agent != nil {
      defs.append(Self.agentDefinition)
      names.append("Agent")
    }
    if self.listModels != nil {
      defs.append(Self.listModelsDefinition)
      names.append(Self.listModelsToolName)
    }
    defs.append(Self.askParentDefinition)
    names.append("AskParent")
    defs.append(Self.askUserDefinition)
    names.append("AskUserQuestion")
    toolDefinitions = defs
    toolNames = names
    toolNameSet = Set(names)
    transcriptExcludedToolNameSet = toolNameSet.subtracting([Self.listModelsToolName])
  }

  func prepareCall(params: HarnessJSONValue?) -> PreparedCall {
    guard let obj = params?.objectValue else {
      return .protocolError("params はオブジェクトである必要があります。")
    }
    guard let name = obj["name"]?.stringValue else {
      return .protocolError("ツール名 name が不正です。")
    }
    guard toolNameSet.contains(name) else {
      return .protocolError("未登録のツールです: \(name)")
    }
    let arguments: [String: HarnessJSONValue]
    if let rawArgs = obj["arguments"] {
      guard let dict = rawArgs.objectValue else {
        return .toolError("arguments はオブジェクトである必要があります。")
      }
      arguments = dict
    } else {
      arguments = [:]
    }

    do {
      return .invoke(try buildInvocation(name: name, arguments: arguments))
    } catch let error as HarnessMCPValidationError {
      return .toolError(error.message)
    } catch {
      return .toolError(String(describing: error))
    }
  }

  private func buildInvocation(
    name: String,
    arguments: [String: HarnessJSONValue]
  ) throws -> Invocation {
    switch name {
    case "Skill":
      guard let handler = skill else {
        throw HarnessMCPValidationError(message: "未登録のツールです: \(name)")
      }
      let input = try Self.validateSkill(arguments)
      return { try await handler(input) }
    case "Agent":
      guard let handler = agent else {
        throw HarnessMCPValidationError(message: "未登録のツールです: \(name)")
      }
      let input = try Self.validateAgent(arguments)
      return { try await handler(input) }
    case Self.listModelsToolName:
      guard let handler = listModels else {
        throw HarnessMCPValidationError(message: "未登録のツールです: \(name)")
      }
      let input = try Self.validateListModels(arguments)
      return { try await handler(input) }
    case "AskParent":
      let input = try Self.validateAskParent(arguments)
      let handler = askParent
      return { try await handler(input) }
    case "AskUserQuestion":
      let input = try Self.validateAskUser(arguments)
      let handler = askUser
      return { try await handler(input) }
    default:
      throw HarnessMCPValidationError(message: "未登録のツールです: \(name)")
    }
  }
}

extension HarnessMCPToolRegistry {
  private static func validateSkill(
    _ args: [String: HarnessJSONValue]
  ) throws -> HarnessSkillInput {
    try rejectUnknownKeys(in: args, allowed: ["skill", "args"], context: "Skill")
    let skill = try requiredString("skill", in: args, context: "Skill")
    let skillArgs = try optionalString("args", in: args, context: "Skill")
    return HarnessSkillInput(skill: skill, args: skillArgs)
  }

  private static func validateAgent(
    _ args: [String: HarnessJSONValue]
  ) throws -> HarnessAgentInput {
    try rejectUnknownKeys(
      in: args,
      allowed: ["prompt", "role", "cli", "model", "skill", "group", "resume"],
      context: "Agent"
    )
    let prompt = try requiredString("prompt", in: args, context: "Agent")
    let role = try optionalString("role", in: args, context: "Agent")
    let cli = try optionalAgentKind("cli", in: args, context: "Agent")
    let model = try optionalString("model", in: args, context: "Agent")
    if let model, model.isEmpty {
      throw HarnessMCPValidationError(message: "Agent.model は 1 文字以上である必要があります。")
    }
    let skill = try optionalString("skill", in: args, context: "Agent")
    let group = try optionalString("group", in: args, context: "Agent")
    if let group, group.isEmpty {
      throw HarnessMCPValidationError(message: "Agent.group は 1 文字以上である必要があります。")
    }
    let resume = try optionalString("resume", in: args, context: "Agent")
    return HarnessAgentInput(
      prompt: prompt,
      role: role,
      cli: cli,
      model: model,
      skill: skill,
      group: group,
      resume: resume
    )
  }

  private static func validateListModels(
    _ args: [String: HarnessJSONValue]
  ) throws -> HarnessListModelsInput {
    let context = listModelsToolName
    try rejectUnknownKeys(in: args, allowed: ["cli", "refresh"], context: context)
    let cli = try optionalAgentKind("cli", in: args, context: context)
    var refresh = false
    if let raw = args["refresh"] {
      guard let value = raw.boolValue else {
        throw HarnessMCPValidationError(message: "\(context).refresh は真偽値である必要があります。")
      }
      refresh = value
    }
    return HarnessListModelsInput(cli: cli, refresh: refresh)
  }

  private static func validateAskParent(
    _ args: [String: HarnessJSONValue]
  ) throws -> HarnessAskParentInput {
    try rejectUnknownKeys(in: args, allowed: ["question"], context: "AskParent")
    let question = try requiredString("question", in: args, context: "AskParent")
    return HarnessAskParentInput(question: question)
  }

  private static func validateAskUser(
    _ args: [String: HarnessJSONValue]
  ) throws -> HarnessAskUserInput {
    try rejectUnknownKeys(in: args, allowed: ["questions"], context: "AskUserQuestion")
    guard let rawQuestions = args["questions"]?.arrayValue else {
      throw HarnessMCPValidationError(
        message: "AskUserQuestion.questions は配列である必要があります。"
      )
    }
    guard !rawQuestions.isEmpty else {
      throw HarnessMCPValidationError(
        message: "AskUserQuestion.questions は 1 件以上である必要があります。"
      )
    }
    let questions = try rawQuestions.enumerated().map { index, element in
      try validateQuestion(element, index: index)
    }
    return HarnessAskUserInput(questions: questions)
  }

  private static func validateQuestion(
    _ value: HarnessJSONValue,
    index: Int
  ) throws -> HarnessUserQuestion {
    let context = "questions[\(index)]"
    guard let obj = value.objectValue else {
      throw HarnessMCPValidationError(message: "\(context) はオブジェクトである必要があります。")
    }
    try rejectUnknownKeys(
      in: obj,
      allowed: ["question", "header", "options", "multiSelect"],
      context: context
    )
    let question = try requiredString("question", in: obj, context: context)
    let header = try requiredString("header", in: obj, context: context)
    guard let rawOptions = obj["options"]?.arrayValue else {
      throw HarnessMCPValidationError(message: "\(context).options は配列である必要があります。")
    }
    let options = try rawOptions.enumerated().map { optIndex, optValue in
      try validateOption(optValue, context: "\(context).options[\(optIndex)]")
    }
    guard let multiSelect = obj["multiSelect"]?.boolValue else {
      throw HarnessMCPValidationError(message: "\(context).multiSelect は真偽値である必要があります。")
    }
    return HarnessUserQuestion(
      question: question,
      header: header,
      options: options,
      multiSelect: multiSelect
    )
  }

  private static func validateOption(
    _ value: HarnessJSONValue,
    context: String
  ) throws -> HarnessUserQuestionOption {
    guard let obj = value.objectValue else {
      throw HarnessMCPValidationError(message: "\(context) はオブジェクトである必要があります。")
    }
    try rejectUnknownKeys(in: obj, allowed: ["label", "description"], context: context)
    let label = try requiredString("label", in: obj, context: context)
    let description = try requiredString("description", in: obj, context: context)
    return HarnessUserQuestionOption(label: label, description: description)
  }

  private static func rejectUnknownKeys(
    in object: [String: HarnessJSONValue],
    allowed: Set<String>,
    context: String
  ) throws {
    for key in object.keys.sorted() where !allowed.contains(key) {
      throw HarnessMCPValidationError(message: "未定義の項目です: \(context).\(key)")
    }
  }

  private static func requiredString(
    _ key: String,
    in object: [String: HarnessJSONValue],
    context: String
  ) throws -> String {
    guard let value = object[key] else {
      throw HarnessMCPValidationError(message: "必須項目が不足しています: \(context).\(key)")
    }
    guard let string = value.stringValue else {
      throw HarnessMCPValidationError(message: "\(context).\(key) は文字列である必要があります。")
    }
    return string
  }

  private static func optionalString(
    _ key: String,
    in object: [String: HarnessJSONValue],
    context: String
  ) throws -> String? {
    guard let value = object[key] else { return nil }
    guard let string = value.stringValue else {
      throw HarnessMCPValidationError(message: "\(context).\(key) は文字列である必要があります。")
    }
    return string
  }

  private static func optionalAgentKind(
    _ key: String,
    in object: [String: HarnessJSONValue],
    context: String
  ) throws -> HarnessAgentKind? {
    try optionalString(key, in: object, context: context).map { raw in
      guard let kind = HarnessAgentKind(rawValue: raw) else {
        throw HarnessMCPValidationError(
          message: "\(context).\(key) は claude・codex・agy のいずれかである必要があります。")
      }
      return kind
    }
  }
}
