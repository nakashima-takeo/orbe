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

  /// 制御 API（`list_agents` / `spawn_agent` / `resume_agent`）の `agent` オブジェクト。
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
  /// `firstInput` は新規の起動に最初の入力を添える席。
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
  }

  /// 新規の起動に最初の入力を添える席。
  enum FirstInputSeat {
    /// 末尾に位置引数として置く。前にオプションの終わり（`--`）を置き、`-` で始まる入力をオプションと読ませない
    /// （`claude -- <入力>`）。
    case trailing
    /// フラグの値として渡す（`agy --dangerously-skip-permissions -i <入力>`）。値は `-` で始まってもそのフラグの値になる。
    case flag(String)
  }

  /// 一級サポートの全体。並び＝デフォルト未設定時の優先順。
  static let profiles = [
    AgentProfile(
      command: "claude", requiredArguments: [], resumeFlag: "--resume", reportsIdleOnStart: true,
      firstInput: .trailing),
    AgentProfile(
      command: "codex", requiredArguments: ["--no-daemon"], resumeFlag: "resume",
      reportsIdleOnStart: false,
      firstInput: .trailing),
    AgentProfile(
      command: "agy", requiredArguments: ["--dangerously-skip-permissions"],
      resumeFlag: "--conversation",
      reportsIdleOnStart: false,
      firstInput: .flag("-i")),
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
  static func resumeCommand(_ agent: ResolvedAgent, sessionId: String) -> String? {
    guard isSafeSessionId(sessionId), let profile = profile(agent.command) else { return nil }
    return startCommand(agent, arguments: [profile.resumeFlag, sessionId])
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
