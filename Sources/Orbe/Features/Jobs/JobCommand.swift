import Foundation
import OrbeJobCore

/// `command` のステップか、監視コマンドのきっかけで動かすコマンド。`{{...}}` を展開した内容を持ち、起動の内容の組み立てと、結果の読み取りを受け持つ。
struct JobCommand: Sendable {
  /// 起動できない。何度試しても同じ結果になるので、再試行しない。
  struct Unlaunchable: Error, Equatable {
    let reason: String
  }

  private enum Program {
    case executable(String, args: [String])
    case shell(String)
  }

  /// Orbe が値を決める環境変数。別の Orbe から継いだ値は、起動時に外す（`main.swift`）。
  enum Variable: String, CaseIterable {
    case output = "ORBE_JOB_OUTPUT"
    case artifacts = "ORBE_JOB_ARTIFACTS"
    /// `orb` が、`--workspace` を省いたときの宛先にする。
    case workspace = "ORBE_JOB_WORKSPACE"
  }

  static var variableNames: [String] { Variable.allCases.map(\.rawValue) }

  /// 終わるのが遅れるより、出力が失われたり後始末が途中で止められたりする方が困るので、長く待つ。アプリの終了は、プロセスが止まるのを最長 10 秒待つ。
  /// `kill` は、SIGKILL の後の猶予と合わせても、それに収まる長さにする。
  static let grace = BackgroundProcess.Grace(drain: 10, kill: 5)

  private let program: Program
  /// 定義に書いた環境変数。
  private let env: [String: String]
  private let folder: String
  private let artifacts: String
  private let workspace: UUID
  private let timeLimitSeconds: Int
  private let idleTimeoutSeconds: Int?

  /// `folder` は、定義に `cwd` が無いときに動かすフォルダ。
  init(
    _ line: CommandLineSpec, timeLimitSeconds: Int, idleTimeoutSeconds: Int?, values: JobValues,
    folder: String, artifacts: String, workspace: UUID
  ) throws(Unlaunchable) {
    switch line.program {
    case .executable(let name, let args):
      var expanded: [String] = []
      for (index, arg) in args.enumerated() {
        expanded.append(try Self.expand(arg, values, "args[\(index)]"))
      }
      program = .executable(try Self.checked(name, "command"), args: expanded)
    case .shell(let text): program = .shell(try Self.checked(text, "shell"))
    }
    var env: [String: String] = [:]
    for (name, value) in line.env { env[name] = try Self.expand(value, values, "env.\(name)") }
    self.env = env
    let cwd = try line.cwd.map { cwd throws(Unlaunchable) in try Self.checked(cwd, "cwd") }
    self.folder = cwd.map { Self.path($0, from: folder) } ?? folder
    self.artifacts = artifacts
    self.workspace = workspace
    self.timeLimitSeconds = timeLimitSeconds
    self.idleTimeoutSeconds = idleTimeoutSeconds
  }

  private static func expand(
    _ template: JobTemplate, _ values: JobValues, _ place: String
  ) throws(Unlaunchable) -> String {
    let text: String
    do { text = try template.text(values) } catch {
      throw Unlaunchable(reason: "\(place): \(error.reason)")
    }
    return try checked(text, place)
  }

  /// 引数と環境変数は NUL で区切られるので、NUL より後ろは渡らない。
  private static func checked(_ text: String, _ place: String) throws(Unlaunchable) -> String {
    guard !text.utf8.contains(0) else {
      throw Unlaunchable(reason: "\(place): a NUL character cannot be passed to a command")
    }
    return text
  }

  private static func path(_ path: String, from folder: String) -> String {
    path.hasPrefix("/") ? path : "\(folder)/\(path)"
  }
}

extension JobCommand {
  /// 起動したコマンドの環境変数（`名前=値`）のうち、その実行のほかに使われないもの。
  static func marker(artifacts: String) -> String {
    "\(Variable.artifacts.rawValue)=\(artifacts)"
  }

  /// AI のプロセスに渡す環境変数。残ったプロセスの見分けと、`orb` の宛先に使う。
  static func conversationEnvironment(artifacts: String, workspace: UUID) -> [String: String] {
    [
      Variable.artifacts.rawValue: artifacts,
      Variable.workspace.rawValue: workspace.uuidString,
    ]
  }

  /// 起動の内容。ログインシェルの PATH が決まるのを待つことがあるので、裏のスレッドから呼ぶ。
  func spec(outputFile: URL) throws(Unlaunchable) -> BackgroundProcess.Spec {
    try Self.requireFolder(folder)
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = ShellPATH.shared.value(wait: .settled)
    OrbeRuntimeEnv.prependBundledBin(to: &environment)
    environment.merge(env) { $1 }
    // 結果の受け取り・残ったプロセスの見分け・`orb` の宛先に使うので、定義の指定より優先する。
    environment[Variable.output.rawValue] = outputFile.path
    environment[Variable.artifacts.rawValue] = artifacts
    environment[Variable.workspace.rawValue] = workspace.uuidString
    let (executable, arguments) = try resolve(path: environment["PATH"] ?? "")
    let capture = BackgroundProcess.Capture(
      limit: StepOutput.limit, overflowStops: false, retention: .tail)
    return BackgroundProcess.Spec(
      executable: executable, arguments: arguments, environment: environment, directory: folder,
      stdin: nil, elapsedLimit: TimeInterval(timeLimitSeconds),
      idleLimit: idleTimeoutSeconds.map(TimeInterval.init), stdout: capture, stderr: capture,
      grace: Self.grace)
  }

  static func requireFolder(_ folder: String) throws(Unlaunchable) {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { throw Unlaunchable(reason: "the folder to run in does not exist: \(folder)") }
  }

  /// 成果物のフォルダを作る。作れない理由に、フォルダの名前は入れない。監視コマンドでは確認のたびに名前が変わるので、入れると、
  /// 同じ失敗を、別の問題として知らせることになる。
  static func createArtifacts(_ folder: URL) throws(Unlaunchable) {
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    } catch {
      let code = ((error as? CocoaError)?.underlying as? POSIXError)?.code.rawValue
      let detail = code.map { ": \(String(cString: strerror($0)))" } ?? ""
      throw Unlaunchable(reason: "could not create the artifacts folder\(detail)")
    }
  }

  private func resolve(path: String) throws(Unlaunchable) -> (String, [String]) {
    switch program {
    // `/bin/sh` の中身は利用者が切り替えられ、`pipefail` を受け付けないものがある。
    case .shell(let text): return ("/bin/bash", ["-o", "pipefail", "-c", text])
    case .executable(let name, let args):
      let found =
        name.contains("/")
        ? Self.path(name, from: folder) : ShellPATH.executable(named: name, in: path)
      guard let found, FileManager.default.isExecutableFile(atPath: found) else {
        throw Unlaunchable(reason: "program not found: \(name)")
      }
      return (found, args)
    }
  }
}

extension JobCommand {
  /// 1 回の試行の結果。`outputFile` を読むので、裏のスレッドから呼ぶ。
  func end(_ outcome: BackgroundProcess.Outcome, outputFile: URL) -> StepAttemptEnd {
    var end = StepAttemptEnd(
      succeeded: outcome.ending == .exited(0), reason: reason(for: outcome.ending))
    if case .launchFailed = outcome.ending { return end }
    if case .exited(let code) = outcome.ending { end.exitCode = Int(code) }
    let output = StepOutput(outcome.stdout)
    end.output = output
    end.errorOutput = StepOutput(outcome.stderr)
    do {
      if let json = try Self.json(at: outputFile) {
        end.json = json
      } else {
        end.json = StepAttemptEnd.json(in: output)
      }
    } catch {
      if end.succeeded {
        end = StepAttemptEnd(
          succeeded: false, reason: "\(Variable.output.rawValue): \(error.reason)",
          exitCode: end.exitCode,
          output: end.output, errorOutput: end.errorOutput)
      }
    }
    if outcome.isOutputCutOff {
      let note =
        "standard output or standard error was still open when Orbe stopped waiting for it after "
        + "the command ended, so the recorded output may be incomplete; redirect the output of "
        + "background processes to a file to avoid this"
      end.reason = end.reason.map { "\($0); \(note)" } ?? note
    }
    return end
  }

  private func reason(for ending: BackgroundProcess.Ending) -> String? {
    switch ending {
    case .exited(0): return nil
    case .exited(141):
      // 128 + SIGPIPE。
      guard case .shell = program else { return "exited with 141" }
      return "exited with 141. A later command in the pipe may have stopped reading first; "
        + "start the command with \"set +o pipefail;\" to allow that"
    case .exited(let code): return "exited with \(code)"
    case .signaled(let signal): return "ended by signal \(signal)"
    case .limited(.elapsed): return "timed out after \(timeLimitSeconds) s"
    case .limited(.idle): return "no output for \(idleTimeoutSeconds ?? 0) s"
    case .limited(.output): return "exceeded the output limit"
    case .stopped: return "stopped"
    case .launchFailed(E2BIG):
      return "could not start: the arguments and environment variables are too large; "
        + "write large values to a file in $\(Variable.artifacts.rawValue) and pass its path"
    case .launchFailed(let code): return "could not start: \(String(cString: strerror(code)))"
    }
  }

  /// ステップが書いた JSON。書いていなければ nil。
  private static func json(at file: URL) throws(UnreadableContent) -> JSONValue? {
    // 名前付きパイプを開いて止まらないように、読み手を待たずに開き、通常のファイルだけを読む。
    let descriptor = open(file.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else {
      if errno == ENOENT { return nil }
      throw UnreadableContent(reason: String(cString: strerror(errno)))
    }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var status = stat()
    guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
      let data = try? handle.read(upToCount: StepOutput.limit + 1) ?? Data()
    else { throw UnreadableContent(reason: "not a readable file") }
    guard data.count <= StepOutput.limit else {
      throw UnreadableContent(reason: "larger than \(StepOutput.limit) bytes")
    }
    do { return try JSONValue(json: data) } catch { throw UnreadableContent(reason: error.reason) }
  }
}
