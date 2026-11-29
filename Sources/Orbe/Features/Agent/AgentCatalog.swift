import Foundation

/// 検出されたエージェント CLI。path は解決済み絶対パス（非対話実行・プラグイン登録にも使う）。
struct AgentCLI: Equatable {
  let command: String
  let path: String
}

/// ある workspace で起動可能なエージェント 1 件。
/// 起動源を直和型で持ち、PATH 検出とカスタム起動コマンドの双方が欠ける不正状態を型で禁止する。
struct ResolvedAgent: Equatable {
  enum Source: Equatable {
    case detected(path: String)
    case custom(command: String, detectedPath: String?)
  }

  let command: String
  let source: Source

  var detectedPath: String? {
    switch source {
    case .detected(let path): path
    case .custom(_, let path): path
    }
  }

  var customCommand: String? {
    switch source {
    case .detected: nil
    case .custom(let command, _): command
    }
  }

  /// 制御 API（`list_agents` / `spawn_agent` / `resume_agent` / `start_task`）の `agent` オブジェクト。
  var controlDict: [String: Any] {
    var dict: [String: Any] = [
      "command": command,
      "path": detectedPath.map { $0 as Any } ?? NSNull(),
    ]
    if let customCommand { dict["launchCommand"] = customCommand }
    return dict
  }
}

/// インストール済みエージェント CLI（claude / codex / agy）の検出。
/// `ShellPATH` が解決した PATH 上で実行ファイルを絶対パスへ解決する
/// （「ユーザーのシェルが見つけるもの＝候補」の契約。GUI アプリの素の PATH に依存しない）。
final class AgentCatalog {
  /// CLI 1 つぶんの静的な知識。`resumeFlag` は `<絶対パス> <requiredArguments> <resumeFlag> <sessionId>` の席。
  /// `reportsIdleOnStart` は Orbe のプラグインがその CLI の起動時 hook に idle を配線しているか
  /// （claude の SessionStart→idle。codex の SessionStart は起動時ではなく最初の入力を送った時点で呼ばれるので、
  /// 配線しても起動時の idle は報告できない）——出所は `docs/spec/agent/plugin-package.md` の event→state 表。
  /// `firstInput` は起動（新規・再開）に最初の入力を添える席。`headless` は裏で非対話に回す能力。
  /// `requiredArguments` は Orbe が起動するとき（新規・再開）コマンド名の直後に必ず置く引数。codex の `--no-daemon` は、
  /// hook と MCP サーバーをタブの端末で動く codex の子として起動させる——共有のデーモン経由だと、hook と MCP サーバーが
  /// デーモンを起動した時点の端末の環境で走り、別のタブを名乗る。agy の `--dangerously-skip-permissions` は、コマンド実行
  /// などの 1 手ごとの確認を出させない——agy の hook はその確認の待ちを知らせないので、確認を出す agy はタブの状態に表れない。
  /// 再開のコマンドを組む時点では会話がどう始まったかを知る材料が無いので、手で始めた会話の再開にも付く。
  struct AgentProfile {
    let command: String
    let requiredArguments: [String]
    let resumeFlag: String
    let reportsIdleOnStart: Bool
    let firstInput: FirstInputSeat
    let headless: HeadlessSupport
  }

  /// 起動（新規・再開）に最初の入力を添える席。
  enum FirstInputSeat {
    /// 末尾に位置引数として置く。前にオプションの終わり（`--`）を置き、`-` で始まる入力をオプションと読ませない
    /// （`claude --resume <id> -- <入力>`）。
    case trailing
    /// フラグの値として渡す（`agy --dangerously-skip-permissions --conversation <id> -i <入力>`）。値は `-` で始まってもそのフラグの値になる。
    case flag(String)
  }

  /// 一級サポートの全体。並び＝デフォルト未設定時の優先順。
  static let profiles = [
    AgentProfile(
      command: "claude", requiredArguments: [], resumeFlag: "--resume", reportsIdleOnStart: true,
      firstInput: .trailing,
      headless: .runs(
        HeadlessCLI(
          arguments: ClaudeHeadless.arguments, environment: ClaudeHeadless.environment,
          reply: ClaudeHeadless.reply, availableTools: ClaudeHeadless.availableTools))),
    AgentProfile(
      command: "codex", requiredArguments: ["--no-daemon"], resumeFlag: "resume",
      reportsIdleOnStart: false,
      firstInput: .trailing,
      headless: .refuses(.toolsNotAllowListable)),
    AgentProfile(
      command: "agy", requiredArguments: ["--dangerously-skip-permissions"],
      resumeFlag: "--conversation",
      reportsIdleOnStart: false,
      firstInput: .flag("-i"),
      headless: .refuses(.noToolOrSessionControl)),
  ]

  static var supported: [String] { profiles.map(\.command) }

  static func profile(_ command: String) -> AgentProfile? {
    profiles.first { $0.command == command }
  }

  /// `spawn_agent` / `resume_agent` が「準備できた」を待てるか（未対応 agent は偽）。
  static func reportsIdleOnStart(_ command: String) -> Bool {
    profile(command)?.reportsIdleOnStart ?? false
  }

  private(set) var agents: [AgentCLI] = []
  /// 一度でも検出を完了したか（detecting を解く判断に使う）。
  private(set) var hasResolved = false
  /// 検出結果が変わった通知（メインスレッドで呼ぶ）。
  var onChange: (() -> Void)?
  /// 検出完了通知（refresh ごとに必ず一度呼ぶ。メインスレッドで呼ぶ）。
  var onResolved: (() -> Void)?
  private var refreshing = false

  /// 裏で再検出する。実行中なら何もしない（パレット開閉の連打で走査を積み上げない）。
  /// 走査するのはファイルシステムだけで、PATH は `ShellPATH` がプロセスで一度捉えた値を読む。
  /// 既に PATH にあるディレクトリへ入る導入（`brew install` 等）はここで見つかり、rc に新しい
  /// ディレクトリを足すインストーラで入れたものは次の Orbe 起動から見える。
  ///
  /// 待ちは `.settled`——ここは背景で走っており、probe の着地を待って困る者がいない。**打ち切って
  /// floor で答えると、検出ゼロがこのセッションの確定結果になる**（オンボーディングは 1 度しか出ない）。
  func refresh() {
    guard !refreshing else { return }
    refreshing = true
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let found = Self.resolve(in: ShellPATH.shared.value(wait: .settled))
      DispatchQueue.main.async {
        guard let self else { return }
        self.refreshing = false
        if self.agents != found {
          self.agents = found
          self.onChange?()
        }
        self.hasResolved = true
        self.onResolved?()
      }
    }
  }

  /// resume コマンドへ埋めてよい sessionId の文字集合（非空・letter / number / `-` / `_` / `.`）。
  /// `resumeCommand` と `restore_sessions` の検証が同じ 1 関数を読む。
  static func isSafeSessionId(_ sessionId: String) -> Bool {
    !sessionId.isEmpty
      && sessionId.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }
  }

  /// 対象 workspace の実効設定を重ねた利用可能エージェント一覧（順序は `supported`）。
  /// カスタム起動コマンドが設定済みなら PATH 未検出でも含める。
  static func availableAgents(detected: [AgentCLI], settings: EffectiveSettings) -> [ResolvedAgent]
  {
    supported.compactMap { command in
      let detectedPath = detected.first { $0.command == command }?.path
      if let custom = settings.agentLaunchCommand(for: command) {
        return ResolvedAgent(
          command: command, source: .custom(command: custom, detectedPath: detectedPath))
      }
      if let detectedPath {
        return ResolvedAgent(command: command, source: .detected(path: detectedPath))
      }
      return nil
    }
  }

  /// 会話を再開するコマンド文字列。未対応の agent、または安全な文字集合（UUID 等）に収まらない
  /// sessionId は nil（呼び出し側が素のシェルへ fallback）。
  static func resumeCommand(
    _ agent: ResolvedAgent, sessionId: String, firstInput: String? = nil
  ) -> String? {
    guard isSafeSessionId(sessionId), let profile = profile(agent.command) else { return nil }
    return startCommand(agent, arguments: [profile.resumeFlag, sessionId], firstInput: firstInput)
  }

  /// 起動するコマンド文字列。
  /// - `.detected(path)`: 解決済みの絶対パスで直接起動し、直後に `requiredArguments`・`arguments`・`firstInput` を置く。
  /// - `.custom(command, _)`: `requiredArguments` は自動付与せず `/bin/sh -c -- '<command> "$@"' _ <extraArgs...>` として
  ///   合成する（macOS の libghostty が組む `exec -l` が子コマンドの `argv[0]` へ掛かるのを避けつつ、
  ///   `-` 始まりのコマンド文字列が `/bin/sh` のオプションと誤認されないよう `--` を挟み、
  ///   環境変数前置・ラッパー・`"$@"` 経由の安全引数受け渡しを 1 経路で成立させる）。
  static func startCommand(
    _ agent: ResolvedAgent, arguments: [String] = [], firstInput: String? = nil
  ) -> String {
    let known = profile(agent.command)
    let inputArgs = known.map { firstInputArguments($0, firstInput) } ?? []
    switch agent.source {
    case .detected(let path):
      return ([path] + (known?.requiredArguments ?? []) + arguments + inputArgs)
        .map(ShellWord.quoted)
        .joined(separator: " ")
    case .custom(let command, _):
      let script = command + " \"$@\""
      let extraArgs = arguments + inputArgs
      return
        (["/bin/sh", "-c", "--", ShellWord.quoted(script), "_"]
        + extraArgs.map(ShellWord.quoted))
        .joined(separator: " ")
    }
  }

  private static func firstInputArguments(_ profile: AgentProfile, _ firstInput: String?)
    -> [String]
  {
    guard let firstInput else { return [] }
    let text = seated(firstInput)
    switch profile.firstInput {
    case .trailing: return ["--", text]
    case .flag(let flag): return [flag, text]
    }
  }

  /// 最初の入力を席に置ける形にする。改行・タブ以外の制御文字（C0・DEL・C1）は空白にする——NUL はコマンドの C 文字列を
  /// そこで切って起動を壊す。
  private static func seated(_ input: String) -> String {
    String(
      String.UnicodeScalarView(
        input.unicodeScalars.map { scalar in
          let control = scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
          return control && scalar != "\n" && scalar != "\t" ? " " : scalar
        }))
  }

  /// PATH 文字列から supported の実行ファイルを解決する（検出の純粋部分）。
  static func resolve(in path: String, fileManager: FileManager = .default) -> [AgentCLI] {
    let dirs = path.split(separator: ":").map(String.init)
    return supported.compactMap { command in
      for dir in dirs where !dir.isEmpty {
        let candidate = dir.hasSuffix("/") ? dir + command : dir + "/" + command
        if fileManager.isExecutableFile(atPath: candidate) {
          return AgentCLI(command: command, path: candidate)
        }
      }
      return nil
    }
  }
}

/// 裏で非対話に回す能力。
enum HeadlessSupport {
  case runs(HeadlessCLI)
  case refuses(HeadlessRefusal)
}

/// 非対話の 1 回の起こし方。依頼文は標準入力で渡す。`arguments`・`environment` の `tools` は許可の規則（組み込みのツール名・
/// `Bash(<コマンドの接頭>:*)`・`mcp__` で始まる MCP のツールの完全名）。`arguments` の `server` は足す MCP サーバー（Orbe 自身の
/// 口）。`environment` は子の環境に上書きする変数で、`tools` には足すサーバーのツールも含める。`reply` は標準出力の 1 行から
/// 最終応答を取り出す（最終応答の行でなければ nil）。`availableTools` は始まりの出来事の行から、その回で使えるツールの名前を
/// 取り出す（始まりの行でなければ nil）。
struct HeadlessCLI {
  let arguments: (_ model: String, _ tools: [String], _ server: HeadlessServer?) -> [String]
  let environment: (_ tools: [String]) -> [String: String]
  let reply: (Data) -> BackgroundAgentReply?
  let availableTools: (Data) -> [String]?

  /// 指定した MCP のツールのうち、`available` に無いもの。
  static func missingTools(_ requested: [String], available: [String]) -> [String] {
    requested.filter { $0.hasPrefix("mcp__") && !available.contains($0) }
  }
}

/// 裏の agent に足す MCP サーバー 1 つ（標準入出力で話す）。`environment` はサーバーに渡す変数で、値は CLI の環境に置き、
/// 設定には名前の参照だけを書く——回の札がコマンド行（プロセス一覧と回の記録）に出ないため。`tools` は許すツールの完全名。
struct HeadlessServer: Equatable {
  let name: String
  let command: String
  let environment: [String: String]
  let tools: [String]
}

/// 裏で回せない理由。
enum HeadlessRefusal: Equatable {
  /// 組み込みツールを「これだけ許可」と指定する手段が無い。禁止の列挙では、版が上がって増えたツールが漏れる。
  case toolsNotAllowListable
  /// 使えるツールの指定も、会話を残さない指定も無い。
  case noToolOrSessionControl
}

/// claude の非対話の契約。
enum ClaudeHeadless {
  /// 組み込みの規則はツール名を `--tools` に、規則そのものを `--allowedTools` に渡す（`Bash(gh search prs:*)` なら Bash を
  /// 持たせ、その接頭のコマンドを許す）。claude は作業ディレクトリの中の読み取り専用のコマンドを規則と関係なく走らせるので、
  /// 次の保証は作業ディレクトリが空であること（`BackgroundRuns` が回ごとに空のディレクトリを作る）を前提にする。MCP のツール
  /// （`mcp__` で始まる名前）を指定しない呼び出しは、利用者の設定・プラグイン・hook・MCP サーバーを一切読まず、指定した規則だけで
  /// 閉じる（作業ディレクトリの外のファイルを引数に取って読むコマンドは、規則に一致していても claude が拒否する）。MCP のツールを
  /// 指定した呼び出しは、利用者が登録した MCP サーバーを名前で
  /// 使うため設定を読み、指定したもの以外は拒否する（`dontAsk`。利用者の bypassPermissions もこれで上書きする）——ただし利用者が
  /// 常に許可にしたツールと hook は効き、設定の `additionalDirectories` の下は指定なしで読める。
  ///
  /// 足すサーバー（`server`）は `--mcp-config` で渡し、そのツールだけを許すものに足す。利用者の MCP のツールを指定しなければ、
  /// 利用者の設定も MCP サーバーも読まない閉じた形のまま、足したサーバーだけが加わる。
  static func arguments(model: String, tools: [String], server: HeadlessServer?) -> [String] {
    let builtins = tools.filter { !$0.hasPrefix("mcp__") }
    var names: [String] = []
    for rule in builtins {
      let name = rule.firstIndex(of: "(").map { String(rule[..<$0]) } ?? rule
      if !names.contains(name) { names.append(name) }
    }
    let allowed = tools + (server?.tools ?? [])
    var args = ["-p", "--model", model, "--tools", names.joined(separator: ",")]
    if !allowed.isEmpty { args += ["--allowedTools", allowed.joined(separator: ",")] }
    if let server { args += ["--mcp-config", mcpConfig(server)] }
    args += [
      "--permission-mode", "dontAsk", "--no-session-persistence",
      "--output-format", "stream-json", "--verbose",
    ]
    if builtins.count == tools.count { args += ["--setting-sources", "", "--strict-mcp-config"] }
    return args
  }

  /// `{"mcpServers": {"<名前>": {"type": "stdio", "command", "args": [], "env"}}}`。`env` は値でなく `${名前}` の参照で、
  /// claude が自分の環境から展開する（値は `HeadlessServer.environment` を CLI の環境に置いたもの）。
  private static func mcpConfig(_ server: HeadlessServer) -> String {
    let config: [String: Any] = [
      "mcpServers": [
        server.name: [
          "type": "stdio", "command": server.command, "args": [String](),
          "env": Dictionary(
            uniqueKeysWithValues: server.environment.keys.map { ($0, "${\($0)}") }),
        ] as [String: Any]
      ]
    ]
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes]),
      let text = String(bytes: data, encoding: .utf8)
    else { preconditionFailure("an MCP config is plain JSON") }
    return text
  }

  /// どちらの呼び出しでも、利用者の CLAUDE.md と auto memory を読まない。`--setting-sources` は auto memory を止めず、
  /// 設定を読む呼び出しでは CLAUDE.md も読むため、環境で止める。MCP のツールを指定した呼び出しは、MCP サーバーの接続を
  /// 待ってから始める——待たないと、起動に数秒かかるサーバーのツールが無いまま始まる。待ちは agent の無出力の上限より短い。
  static func environment(tools: [String]) -> [String: String] {
    var env = [
      "CLAUDE_CODE_DISABLE_CLAUDE_MDS": "1",
      "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1",
    ]
    if tools.contains(where: { $0.hasPrefix("mcp__") }) {
      env["CLAUDE_CODE_MCP_STARTUP_WAIT_MS"] = String(Int(mcpStartupWait * 1000))
    }
    return env
  }

  static let mcpStartupWait: TimeInterval = 60

  /// 出来事の流れの最初の `system`/`init` が、その回で使えるツールの名前を持つ。
  static func availableTools(_ line: Data) -> [String]? {
    guard
      let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
      event["type"] as? String == "system", event["subtype"] as? String == "init"
    else { return nil }
    return event["tools"] as? [String] ?? []
  }

  /// 出来事の流れのうち、最後の `result` が最終応答。失敗で終わった回は本文を持たず、理由を `errors` に入れる。
  static func reply(_ line: Data) -> BackgroundAgentReply? {
    guard
      let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
      event["type"] as? String == "result"
    else { return nil }
    let text =
      event["result"] as? String ?? (event["errors"] as? [String] ?? []).joined(separator: "\n")
    return BackgroundAgentReply(text: text, isError: event["is_error"] as? Bool ?? false)
  }
}

extension HeadlessRefusal {
  var message: String {
    switch self {
    case .toolsNotAllowListable: "its built-in tools cannot be allow-listed"
    case .noToolOrSessionControl: "it cannot limit tools or skip saving the session"
    }
  }
}
