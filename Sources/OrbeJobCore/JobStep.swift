import Foundation

public struct JobStep: Equatable, Sendable {
  public let id: String
  public let dependsOn: Set<String>
  public let join: Join
  public let on: CompletionCondition
  public let when: JobExpression?
  public let resources: Set<String>
  public let timeoutSeconds: Int?
  public let allowFailure: Bool
  public let action: Action

  public enum Join: String, CaseIterable, Sendable { case all, any, allSettled }

  public enum Action: Equatable, Sendable {
    case command(CommandStep)
    case harness(HarnessStep)
    case subjob(job: String, params: [String: ParameterTemplate])
  }

  public var timeLimitSeconds: Int? {
    if case .subjob = action { timeoutSeconds } else { attemptTimeLimitSeconds }
  }

  public var attemptTimeLimitSeconds: Int { timeoutSeconds ?? Self.defaultTimeLimitSeconds }

  public static let defaultTimeLimitSeconds = 24 * 60 * 60

  static func read(_ fields: FieldReader) -> JobStep? {
    let id = fields.required("id")?.identifier()
    let dependsOn = fields.optional("dependsOn")
    let join = fields.optional("join")
    let on = fields.optional("on")
    if dependsOn == nil || dependsOn?.value == .array([]) {
      for given in [join, on].compactMap({ $0 }) {
        fields.log.report(given.place, "has no effect without dependsOn")
      }
    } else if let on, join?.value == .string(Join.allSettled.rawValue) {
      fields.log.report(on.place, "has no effect when join is allSettled")
    }
    let predecessors = dependsOn?.set { $0.identifier() } ?? []
    let joinValue = join?.choice(Join.self) ?? .all
    let onValue = on?.choice(CompletionCondition.self) ?? .succeeded
    let when = fields.optional("when")?.condition()
    let resources = fields.optional("resources")?.set { $0.identifier() } ?? []
    let timeout = fields.optional("timeoutSeconds")?.seconds()
    let allowFailure = fields.optional("allowFailure")?.boolean() ?? false
    let action = fields.kind([
      "command": { CommandStep.read($0).map(Action.command) },
      "harness": { HarnessStep.read($0).map(Action.harness) },
      "subjob": { fields in
        let job = fields.required("job")?.identifier()
        let params = fields.optional("params").flatMap(ParameterTemplate.readFields) ?? [:]
        return job.map { .subjob(job: $0, params: params) }
      },
    ])
    guard let id, let action else { return nil }
    return JobStep(
      id: id, dependsOn: predecessors, join: joinValue, on: onValue, when: when,
      resources: resources, timeoutSeconds: timeout, allowFailure: allowFailure, action: action)
  }
}

public enum CompletionCondition: String, CaseIterable, Sendable {
  case succeeded, failed
  case any
}

public struct CommandStep: Equatable, Sendable {
  public let commandLine: CommandLineSpec
  public let idleTimeoutSeconds: Int?
  public let retry: Retry?

  public struct Retry: Equatable, Sendable {
    public let count: Int
    public let delaySeconds: Int

    static func read(_ fields: FieldReader) -> Retry? {
      let count = fields.required("count")?.integer(in: 1...100)
      let delay = fields.optional("delaySeconds")?.seconds(from: 0) ?? 0
      return count.map { Retry(count: $0, delaySeconds: delay) }
    }
  }

  static func read(_ fields: FieldReader) -> CommandStep? {
    let line = CommandLineSpec.read(fields)
    let idle = fields.optional("idleTimeoutSeconds")?.seconds()
    let retry = fields.optional("retry")?.object(Retry.read)
    return line.map { CommandStep(commandLine: $0, idleTimeoutSeconds: idle, retry: retry) }
  }
}

public struct CommandLineSpec: Equatable, Sendable {
  public enum Program: Equatable, Sendable {
    case executable(String, args: [JobTemplate])
    case shell(String)
  }

  public let program: Program
  public let env: [String: JobTemplate]
  public let cwd: String?

  static func read(_ fields: FieldReader) -> CommandLineSpec? {
    let command = fields.optional("command")
    let shell = fields.optional("shell")
    let args = fields.optional("args")
    let env = fields.optional("env")?.environment() ?? [:]
    let cwd = fields.optional("cwd")?.path()
    let program: Program?
    switch (command, shell) {
    case (let command?, nil):
      let arguments = args?.elements() ?? []
      let name = command.executable()
      let shellArguments = name.flatMap { ShellArguments(of: $0, arguments) }
      let templates = arguments.enumerated().compactMap { index, argument -> JobTemplate? in
        if argument.embedsValue, let problem = shellArguments?.problem(ofEmbeddingAt: index) {
          return argument.fail(problem)
        }
        return argument.template()
      }
      program = name.map { .executable($0, args: templates) }
    case (nil, let shell?):
      if let args, args.value != .array([]) {
        fields.log.report(args.place, "goes with command, not with shell")
      }
      program = shell.shellText().map(Program.shell)
    default:
      fields.log.report(
        fields.place,
        "write exactly one of command (a program, with args) and shell (a shell command line)")
      program = nil
    }
    return program.map { CommandLineSpec(program: $0, env: env, cwd: cwd) }
  }

  var references: [(field: String, reference: JobReference)] {
    var result: [(String, JobReference)] = []
    if case .executable(_, let args) = program {
      for (index, arg) in args.enumerated() {
        result += arg.references.map { ("args[\(index)]", $0) }
      }
    }
    for (name, value) in env.sorted(by: { $0.key < $1.key }) {
      result += value.references.map { (JSONCursor.join("env", name), $0) }
    }
    return result
  }
}

public enum JobEnvironmentName: String, CaseIterable, Sendable {
  case output = "ORBE_JOB_OUTPUT"
  case artifacts = "ORBE_JOB_ARTIFACTS"
  case workspace = "ORBE_JOB_WORKSPACE"

  public static func workspaceId(in environment: [String: String]) -> UUID? {
    environment[workspace.rawValue].flatMap(UUID.init(uuidString:))
  }
}

private struct ShellArguments {
  private static let names: Set = ["sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish"]

  private let script: Range<Int>
  private let option: (index: Int, text: String)?

  init?(of command: String, _ args: [JSONCursor]) {
    guard Self.isShell(command) else { return nil }
    let texts = args.map { argument in
      if case .string(let text) = argument.value { text } else { "" }
    }
    let options = texts.prefix { $0.wholeMatch(of: /-[ceilux]+/) != nil }
    let leading = texts.dropFirst(options.count).prefix(
      options.contains { $0.contains("c") } ? 2 : 1)
    script = leading.indices
    option = zip(leading.indices, leading).first { ["-", "+"].contains($1.unicodeScalars.first) }
      .map { (index: $0, text: $1) }
  }

  private static func isShell(_ command: String) -> Bool {
    guard let name = command.unicodeScalars.split(separator: "/").last else { return false }
    return names.contains(String(name).folding(options: .caseInsensitive, locale: nil))
  }

  func problem(ofEmbeddingAt index: Int) -> String? {
    if let option, option.index < index {
      return "cannot tell whether the shell runs {{...}} here as a command, because of "
        + "\"\(option.text)\"; write no options except -c, -e, -i, -l, -u and -x (turn on the "
        + "others in the script, as in set -o pipefail), or set {{...}} in env and read it as "
        + "\"$NAME\""
    }
    guard script.contains(index) else { return nil }
    return
      "the shell may run {{...}} here as a command; set it in env and read it as \"$NAME\", or "
      + "pass it after a script file or after -c, a script and a name (bash -c '...' _ {{...}})"
  }
}

public struct HarnessStep: Equatable, Sendable {
  public enum CLI: String, CaseIterable, Sendable { case claude, codex, agy }

  public let prompt: JobTemplate
  public let skill: String?
  public let agent: String?
  public let cli: CLI?
  public let model: String?
  public let effort: String?
  public let policies: HarnessPolicies
  public let continueFrom: String?

  static func read(_ fields: FieldReader) -> HarnessStep? {
    let prompt = fields.required("prompt")?.nonEmpty()?.template()
    let skill = fields.optional("skill")?.text()
    let agent = fields.optional("agent")
    let cli = fields.optional("cli")
    let model = fields.optional("model")
    let effort = fields.optional("effort")
    let policies = HarnessPolicies.read(fields)
    let continueFrom = fields.optional("continueFrom")
    if continueFrom != nil {
      for given in [agent, cli, model, effort].compactMap({ $0 }) {
        fields.log.report(given.place, "is decided by the conversation that continueFrom continues")
      }
    } else {
      if let model, cli == nil {
        fields.log.report(model.place, "needs cli (a model belongs to one CLI)")
      }
      if let effort, model == nil {
        fields.log.report(effort.place, "needs model (effort values depend on the model)")
      }
    }
    let source = continueFrom?.identifier()
    let (agentName, cliName) = (agent?.text(), cli?.choice(CLI.self))
    let (modelName, effortName) = (model?.text(), effort?.text())
    return prompt.map {
      HarnessStep(
        prompt: $0, skill: skill, agent: agentName, cli: cliName, model: modelName,
        effort: effortName, policies: policies, continueFrom: source)
    }
  }
}

public enum ParameterTemplate: Equatable, Sendable {
  case constant(JSONValue)
  case template(JobTemplate)
  case array([ParameterTemplate])
  case object([String: ParameterTemplate])

  private static func read(_ cursor: JSONCursor) -> ParameterTemplate? {
    switch cursor.value {
    case .null, .bool, .number: .constant(cursor.value)
    case .string: cursor.template().map { .template($0) }
    case .array: cursor.elements().map { .array($0.compactMap(read)) }
    case .object: readFields(cursor).map { .object($0) }
    }
  }

  static func readFields(_ cursor: JSONCursor) -> [String: ParameterTemplate]? {
    cursor.entries()?.reduce(into: [:]) { result, entry in
      if JobTemplate.isEmbedded(in: entry.key) {
        cursor.log.report(entry.cursor.place, "{{...}} is not expanded in a field name")
      }
      result[entry.key] = read(entry.cursor)
    }
  }

  public func value(_ values: JobValues) throws(ExpressionValueError) -> JSONValue {
    let value = try expanded(values)
    guard value.fits() else { throw .nestedTooDeep }
    return value
  }

  private func expanded(_ values: JobValues) throws(ExpressionValueError) -> JSONValue {
    switch self {
    case .constant(let value): return value
    case .template(let template): return try template.value(values)
    case .array(let items):
      var result: [JSONValue] = []
      for item in items { result.append(try item.expanded(values)) }
      return .array(result)
    case .object(let fields):
      var result: [String: JSONValue] = [:]
      for (key, item) in fields { result[key] = try item.expanded(values) }
      return .object(result)
    }
  }

  var references: [JobReference] {
    switch self {
    case .constant: []
    case .template(let template): template.references
    case .array(let items): items.flatMap(\.references)
    case .object(let fields): fields.sorted { $0.key < $1.key }.flatMap(\.value.references)
    }
  }
}

extension JSONCursor {
  fileprivate func path() -> String? {
    guard let text = text() else { return nil }
    guard text.unicodeScalars.first != "~" else {
      return fail(
        "~ is not expanded here; write an absolute path, or a path relative to the folder to run "
          + "in")
    }
    return text
  }

  fileprivate func executable() -> String? {
    guard let text = path() else { return nil }
    if !text.unicodeScalars.contains("/"), text.contains(where: \.isWhitespace) {
      return fail(
        "must be a program name or path; put arguments in args, or write a shell command line in "
          + "shell")
    }
    return text
  }

  fileprivate var embedsValue: Bool {
    guard case .string(let text) = value else { return false }
    return JobTemplate.isEmbedded(in: text)
  }

  fileprivate func shellText() -> String? {
    guard let text = nonEmpty()?.string() else { return nil }
    guard !JobTemplate.isEmbedded(in: text) else {
      return fail(
        "{{...}} is not allowed in a shell command line; set it in env and read it as \"$NAME\"")
    }
    return text
  }

  fileprivate func environment() -> [String: JobTemplate]? {
    entries()?.reduce(into: [:]) { result, entry in
      if entry.key.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) == nil {
        log.report(entry.cursor.place, "not a name of an environment variable")
      } else if JobEnvironmentName(rawValue: entry.key) != nil {
        log.report(entry.cursor.place, "is set by Orbe and cannot be changed")
      }
      result[entry.key] = entry.cursor.template()
    }
  }
}
