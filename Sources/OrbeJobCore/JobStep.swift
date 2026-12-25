import Foundation

public struct JobStep: Equatable, Sendable {
  public let id: String
  /// 空なら、実行の始まりに始める。
  public let dependsOn: Set<String>
  public let join: Join
  /// 先行ステップがどの終わり方をしたら続けるか。`join` が `allSettled` のときは使わない。
  public let on: CompletionCondition
  public let when: JobExpression?
  public let resources: Set<String>
  /// 定義に書いた、1 回の試行を打ち切るまでの時間。省いたときに効く値は `timeLimitSeconds`。`subjob` では、呼ばれた実行がリソースなどを待つ時間も含めて、終わるまでの全体を数える。
  public let timeoutSeconds: Int?
  /// 失敗しても、実行全体の失敗に数えない。
  public let allowFailure: Bool
  public let action: Action

  public enum Join: String, CaseIterable, Sendable { case all, any, allSettled }

  public enum Action: Equatable, Sendable {
    case command(CommandStep)
    case harness(HarnessStep)
    /// `params` は、呼び出すジョブへ渡す値。
    case subjob(job: String, params: [String: ParameterTemplate])
  }

  /// 1 回の試行を打ち切るまでの時間。nil なら打ち切らない。
  public var timeLimitSeconds: Int? {
    if case .subjob = action { timeoutSeconds } else { attemptTimeLimitSeconds }
  }

  /// `command` と `harness` のステップの、1 回の試行を打ち切るまでの時間。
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

/// ステップやジョブがどの終わり方をしたら続きを始めるか。
public enum CompletionCondition: String, CaseIterable, Sendable {
  case succeeded, failed
  /// 成功か失敗。スキップは含まない。
  case any
}

public struct CommandStep: Equatable, Sendable {
  public let commandLine: CommandLineSpec
  public let idleTimeoutSeconds: Int?
  public let retry: Retry?

  public struct Retry: Equatable, Sendable {
    /// 最初の 1 回に加えて試す回数。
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

/// 外部プログラムの起動。`command` のステップと監視コマンドで共通。
public struct CommandLineSpec: Equatable, Sendable {
  public enum Program: Equatable, Sendable {
    case executable(String, args: [JobTemplate])
    case shell(String)
  }

  public let program: Program
  public let env: [String: JobTemplate]
  /// nil は、ステップなら実行場所、監視コマンドならワークスペースのフォルダ。相対パスも、そこを起点に解決する。
  public let cwd: String?

  static func read(_ fields: FieldReader) -> CommandLineSpec? {
    let command = fields.optional("command")
    let shell = fields.optional("shell")
    let args = fields.optional("args")
    let env = fields.optional("env")?.environment() ?? [:]
    let cwd = fields.optional("cwd")?.text()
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

  /// 参照と、それを書いた項目。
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

/// シェルに渡す引数のうち、シェルがコマンドとして実行しうるもの。オプションの書き方はシェルごとに違い、列挙しきれない（ksh と fish の
/// `-C` は、次の引数を実行する）。どのシェルでも意味の決まる形だけを読み、それ以外の形では、すべての引数を疑う。
private struct ShellArguments {
  private static let names: Set = ["sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish"]

  /// スクリプトのファイル。`-c` があれば、スクリプトと `$0` の名前。fish は、スクリプトの後もオプションの解釈を続けるので、名前も含める。
  private let script: Range<Int>
  /// `script` の位置に書かれた、読み方の決まらないオプション。
  private let option: (index: Int, text: String)?

  /// `command` がシェルでなければ nil。
  init?(of command: String, _ args: [JSONCursor]) {
    guard Self.isShell(command) else { return nil }
    let texts = args.map { argument in
      if case .string(let text) = argument.value { text } else { "" }
    }
    // どのシェルでも値を取らない文字だけから成るオプションの並び。
    let options = texts.prefix { $0.wholeMatch(of: /-[ceilux]+/) != nil }
    let leading = texts.dropFirst(options.count).prefix(
      options.contains { $0.contains("c") } ? 2 : 1)
    script = leading.indices
    option = zip(leading.indices, leading).first { ["-", "+"].contains($1.unicodeScalars.first) }
      .map { (index: $0, text: $1) }
  }

  /// macOS のファイルシステムは、既定で大文字と小文字を区別しない。`/bin/BASH` も、`s` の異体字を使った `/bin/ſh` も、シェルが動く。
  private static func isShell(_ command: String) -> Bool {
    guard let name = command.unicodeScalars.split(separator: "/").last else { return false }
    return names.contains(String(name).folding(options: .caseInsensitive, locale: nil))
  }

  /// `index` 番目の引数に `{{...}}` を書けない理由。書けるなら nil。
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
  public let role: String?
  public let cli: CLI?
  public let model: String?
  public let policies: HarnessPolicies
  /// 会話を引き継ぐ先行ステップ。
  public let continueFrom: String?

  static func read(_ fields: FieldReader) -> HarnessStep? {
    let prompt = fields.required("prompt")?.nonEmpty()?.template()
    let skill = fields.optional("skill")?.text()
    let role = fields.optional("role")
    let cli = fields.optional("cli")
    let model = fields.optional("model")
    let policies = HarnessPolicies.read(fields)
    let continueFrom = fields.optional("continueFrom")
    if continueFrom != nil {
      for given in [role, cli, model].compactMap({ $0 }) {
        fields.log.report(given.place, "is decided by the conversation that continueFrom continues")
      }
    } else if let model, cli == nil {
      fields.log.report(model.place, "needs cli (a model belongs to one CLI)")
    }
    let source = continueFrom?.identifier()
    let (roleName, cliName, modelName) = (role?.text(), cli?.choice(CLI.self), model?.text())
    return prompt.map {
      HarnessStep(
        prompt: $0, skill: skill, role: roleName, cli: cliName, model: modelName,
        policies: policies, continueFrom: source)
    }
  }
}

/// 呼び出すジョブへ渡す値。文字列は、配列とオブジェクトの中のものも展開する。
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
  /// プログラムの名前かパス。`/` の無い名前に空白があれば、シェルへ渡すつもりの文字列とみなす。
  fileprivate func executable() -> String? {
    guard let text = text() else { return nil }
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

  /// シェルが解釈する文字列。値を埋め込むと、値の中の記号もシェルが解釈するので、`{{...}}` を受け付けない。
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
      }
      result[entry.key] = entry.cursor.template()
    }
  }
}
